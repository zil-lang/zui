// ZUI GPU RenderPlan & Backend Contract (`zui_gfx`):
// Content-requirement RenderPlan, visibility culling & state batching, PreparedFrame + PassAuthority,
// Device/Surface resource lease & FrameTicket accounting, PipelineKey, and offline WGSL shader
// reflection manifest verification (v0.6.2 §5.4, §6.1, §6.5 + GM Review #4).
//
// All public types and functions are exported from canonical `lib.zil` (ZIL-MOD-DEDUP).

import zui_abi;
import zui_2d;

pub fn package_version() -> u32 {
    return 602u32;
}

// ============================================================================
// Part 1: Content-Requirement Pass Model (`RenderPlan`, v0.6.2 §5.4 & GM #4)
// ============================================================================

pub enum PixelFormat {
    Rgba8UnormSrgb,
    Bgra8UnormSrgb,
    Rgba16Float,
    R8Unorm,
    Depth24PlusStencil8,
    Depth32Float,
    Stencil8,
}

pub fn pixel_format_eq(a: PixelFormat, b: PixelFormat) -> bool {
    return pixel_format_tag(a) == pixel_format_tag(b);
}

pub fn pixel_format_tag(f: PixelFormat) -> u64 {
    f match {
        PixelFormat.Rgba8UnormSrgb => { return 1u64; }
        PixelFormat.Bgra8UnormSrgb => { return 2u64; }
        PixelFormat.Rgba16Float => { return 3u64; }
        PixelFormat.R8Unorm => { return 4u64; }
        PixelFormat.Depth24PlusStencil8 => { return 5u64; }
        PixelFormat.Depth32Float => { return 6u64; }
        PixelFormat.Stencil8 => { return 7u64; }
    };
}

pub fn pixel_format_is_color_renderable(f: PixelFormat) -> bool {
    f match {
        PixelFormat.Rgba8UnormSrgb => { return true; }
        PixelFormat.Bgra8UnormSrgb => { return true; }
        PixelFormat.Rgba16Float => { return true; }
        PixelFormat.R8Unorm => { return true; }
        _ => { return false; }
    };
}

pub enum AttachmentLoadOp {
    Load,
    Clear,
    DiscardPrevious,
}

pub fn load_op_eq(a: AttachmentLoadOp, b: AttachmentLoadOp) -> bool {
    let ta: u32 = a match {
        AttachmentLoadOp.Load => { 1u32 }
        AttachmentLoadOp.Clear => { 2u32 }
        AttachmentLoadOp.DiscardPrevious => { 3u32 }
    };
    let tb: u32 = b match {
        AttachmentLoadOp.Load => { 1u32 }
        AttachmentLoadOp.Clear => { 2u32 }
        AttachmentLoadOp.DiscardPrevious => { 3u32 }
    };
    return ta == tb;
}

pub enum AttachmentStoreOp {
    Store,
    Discard,
}

pub fn store_op_eq(a: AttachmentStoreOp, b: AttachmentStoreOp) -> bool {
    let ta: u32 = a match {
        AttachmentStoreOp.Store => { 1u32 }
        AttachmentStoreOp.Discard => { 2u32 }
    };
    let tb: u32 = b match {
        AttachmentStoreOp.Store => { 1u32 }
        AttachmentStoreOp.Discard => { 2u32 }
    };
    return ta == tb;
}

pub enum ResolveAction {
    None,
    ResolveToTarget(u64),
}

pub enum AttachmentAspect {
    Color,
    Depth,
    Stencil,
    DepthStencil,
}

pub enum TargetBackend {
    Vulkan,
    D3D12,
    Metal,
    WebGpu,
    Software,
}

pub enum PassKind {
    MainOpaque,
    HudOverlay,
    OffscreenIsolation,
    WorldPanel,
    AtlasUpload,
    ShadowOrBlur,
}

pub struct AttachmentAccess {
    pub target_id: u64,
    pub subresource: u32,
    pub aspect: AttachmentAspect,
    pub format: PixelFormat,
    pub sample_count: u8,
    pub load_op: AttachmentLoadOp,
    pub store_op: AttachmentStoreOp,
    pub resolve: ResolveAction,
    pub clear_color: zui_abi.LinearRgba,
    pub has_subsequent_reader: bool,
    pub full_coverage_proven: bool,
    pub preserves_prior_scene: bool,
}

impl AttachmentAccess {
    pub fn preserved_hud_target(target_id: u64, format: PixelFormat) -> AttachmentAccess {
        return AttachmentAccess {
            target_id: target_id,
            subresource: 0u32,
            aspect: AttachmentAspect.Color,
            format: format,
            sample_count: 1u8,
            load_op: AttachmentLoadOp.Load,
            store_op: AttachmentStoreOp.Store,
            resolve: ResolveAction.None,
            clear_color: zui_abi.LinearRgba.transparent(),
            has_subsequent_reader: true,
            full_coverage_proven: false,
            preserves_prior_scene: true,
        };
    }

    pub fn cleared_color_target(
        target_id: u64,
        format: PixelFormat,
        clear_color: zui_abi.LinearRgba,
        has_subsequent_reader: bool
    ) -> AttachmentAccess {
        return AttachmentAccess {
            target_id: target_id,
            subresource: 0u32,
            aspect: AttachmentAspect.Color,
            format: format,
            sample_count: 1u8,
            load_op: AttachmentLoadOp.Clear,
            store_op: AttachmentStoreOp.Store,
            resolve: ResolveAction.None,
            clear_color: clear_color,
            has_subsequent_reader: has_subsequent_reader,
            full_coverage_proven: false,
            preserves_prior_scene: false,
        };
    }

    pub fn full_coverage_overwrite_target(
        target_id: u64,
        format: PixelFormat,
        has_subsequent_reader: bool
    ) -> AttachmentAccess {
        return AttachmentAccess {
            target_id: target_id,
            subresource: 0u32,
            aspect: AttachmentAspect.Color,
            format: format,
            sample_count: 1u8,
            load_op: AttachmentLoadOp.DiscardPrevious,
            store_op: AttachmentStoreOp.Store,
            resolve: ResolveAction.None,
            clear_color: zui_abi.LinearRgba.transparent(),
            has_subsequent_reader: has_subsequent_reader,
            full_coverage_proven: true,
            preserves_prior_scene: false,
        };
    }

    // Tile-GPU friendly transient MSAA color source: resolves into resolve_target and discards MSAA source.
    pub fn transient_msaa_color(
        msaa_target_id: u64,
        resolve_target_id: u64,
        format: PixelFormat,
        sample_count: u8,
        clear_color: zui_abi.LinearRgba
    ) -> AttachmentAccess {
        return AttachmentAccess {
            target_id: msaa_target_id,
            subresource: 0u32,
            aspect: AttachmentAspect.Color,
            format: format,
            sample_count: sample_count,
            load_op: AttachmentLoadOp.Clear,
            store_op: AttachmentStoreOp.Discard,
            resolve: ResolveAction.ResolveToTarget(resolve_target_id),
            clear_color: clear_color,
            has_subsequent_reader: false,
            full_coverage_proven: false,
            preserves_prior_scene: false,
        };
    }

    pub fn transient_stencil(target_id: u64) -> AttachmentAccess {
        return AttachmentAccess {
            target_id: target_id,
            subresource: 0u32,
            aspect: AttachmentAspect.Stencil,
            format: PixelFormat.Stencil8,
            sample_count: 1u8,
            load_op: AttachmentLoadOp.Clear,
            store_op: AttachmentStoreOp.Discard,
            resolve: ResolveAction.None,
            clear_color: zui_abi.LinearRgba.transparent(),
            has_subsequent_reader: false,
            full_coverage_proven: false,
            preserves_prior_scene: false,
        };
    }

    pub fn retained_depth(target_id: u64, format: PixelFormat) -> AttachmentAccess {
        return AttachmentAccess {
            target_id: target_id,
            subresource: 0u32,
            aspect: AttachmentAspect.Depth,
            format: format,
            sample_count: 1u8,
            load_op: AttachmentLoadOp.Clear,
            store_op: AttachmentStoreOp.Store,
            resolve: ResolveAction.None,
            clear_color: zui_abi.LinearRgba.transparent(),
            has_subsequent_reader: true,
            full_coverage_proven: false,
            preserves_prior_scene: false,
        };
    }
}

pub struct PassDependency {
    pub from_pass: i64,
    pub to_pass: i64,
    pub target_id: u64,
    pub subresource: u32,
}

pub struct PassDesc {
    pub pass_id: u64,
    pub kind: PassKind,
    pub viewport: zui_abi.RectF,
    pub scissor: zui_abi.RectI,
    pub color_attachments: Vec<AttachmentAccess>,
    pub depth_stencil: Option<AttachmentAccess>,
    pub batch_start: i64,
    pub batch_count: i64,
}

impl PassDesc {
    pub fn new(pass_id: u64, kind: PassKind, viewport: zui_abi.RectF, scissor: zui_abi.RectI) -> PassDesc {
        return PassDesc {
            pass_id: pass_id,
            kind: kind,
            viewport: viewport,
            scissor: scissor,
            color_attachments: Vec.new(),
            depth_stencil: Option.<AttachmentAccess>.None(),
            batch_start: 0,
            batch_count: 0,
        };
    }
}

pub struct RenderPassPlan {
    pub desc: PassDesc,
    pub is_borrowed_host_pass: bool,
    pub allows_transient_memory: bool,
}

pub enum PlanValidationError {
    DiscardPreviousOnPreservedScene(u64),
    DiscardPreviousWithoutCoverageProof(u64),
    DiscardStoreWithSubsequentReader(u64),
    ResolveMissingMsaaSource(u64),
    BorrowedPassMutatesAttachmentOps(u64),
    InvalidDependencyOrder(i64),
    EmptyColorAttachments(u64),
    DeviceLost,
    DeviceMismatch,
    SurfaceDetached,
    SurfaceMismatch,
    StaleEnvRev,
    InvalidTicket,
}

pub struct RenderPlan {
    pub root: zui_abi.RootId,
    pub surface: zui_abi.SurfaceId,
    pub device: zui_abi.DeviceId,
    pub env_rev: u64,
    pub output_seq: zui_abi.OutputSeq,
    pub passes: Vec<RenderPassPlan>,
    pub dependencies: Vec<PassDependency>,
}

fn validate_attachment(att: AttachmentAccess, kind: PassKind, is_borrowed: bool) -> ()!PlanValidationError {
    if is_borrowed {
        // v0.6.2 §5.4 & §6.1: In a borrowed host pass, ZUI MUST NOT mutate load/clear/store/resolve.
        let bad_load = !load_op_eq(att.load_op, AttachmentLoadOp.Load);
        let bad_store = !store_op_eq(att.store_op, AttachmentStoreOp.Store);
        let bad_resolve = att.resolve match {
            ResolveAction.None() => { false }
            ResolveAction.ResolveToTarget(_) => { true }
        };
        if bad_load || bad_store || bad_resolve {
            return .err(PlanValidationError.BorrowedPassMutatesAttachmentOps(att.target_id));
        }
    }

    let is_hud = kind match {
        PassKind.HudOverlay => { true }
        _ => { false }
    };

    if load_op_eq(att.load_op, AttachmentLoadOp.DiscardPrevious) {
        if att.preserves_prior_scene || is_hud {
            return .err(PlanValidationError.DiscardPreviousOnPreservedScene(att.target_id));
        }
        if !att.full_coverage_proven {
            return .err(PlanValidationError.DiscardPreviousWithoutCoverageProof(att.target_id));
        }
    }

    if store_op_eq(att.store_op, AttachmentStoreOp.Discard) {
        // Tile-GPU invariant: NEVER discard an attachment that has a subsequent reader!
        if att.has_subsequent_reader {
            return .err(PlanValidationError.DiscardStoreWithSubsequentReader(att.target_id));
        }
    }

    att.resolve match {
        ResolveAction.None() => {}
        ResolveAction.ResolveToTarget(_) => {
            if att.sample_count <= 1u8 {
                return .err(PlanValidationError.ResolveMissingMsaaSource(att.target_id));
            }
        }
    };
    return ();
}

fn lower_attachment_for_backend(att: AttachmentAccess, backend: TargetBackend) -> AttachmentAccess {
    var out = att;
    backend match {
        TargetBackend.WebGpu => {
            // v0.6.2 §5.4: WebGPU has no LoadOp::DiscardPrevious -> legally lower to LoadOp::Clear.
            if load_op_eq(out.load_op, AttachmentLoadOp.DiscardPrevious) {
                out.load_op = AttachmentLoadOp.Clear;
            }
        }
        _ => {}
    };
    return out;
}

impl RenderPlan {
    pub fn new() -> RenderPlan {
        return RenderPlan {
            root: zui_abi.RootId.invalid(),
            surface: zui_abi.SurfaceId.invalid(),
            device: zui_abi.DeviceId.invalid(),
            env_rev: 0u64,
            output_seq: zui_abi.OutputSeq { seq: 0u64 },
            passes: Vec.new(),
            dependencies: Vec.new(),
        };
    }

    pub fn new_for_target(
        root: zui_abi.RootId,
        surface: zui_abi.SurfaceId,
        device: zui_abi.DeviceId,
        env_rev: u64,
        output_seq: zui_abi.OutputSeq
    ) -> RenderPlan {
        return RenderPlan {
            root: root,
            surface: surface,
            device: device,
            env_rev: env_rev,
            output_seq: output_seq,
            passes: Vec.new(),
            dependencies: Vec.new(),
        };
    }

    pub fn pass_count(self^) -> i64 { return self.passes.len(); }
    pub fn dependency_count(self^) -> i64 { return self.dependencies.len(); }

    pub fn add_pass(self~, pass: RenderPassPlan) -> i64 {
        let idx = self.passes.len();
        self.passes.push(pass);
        return idx;
    }

    pub fn add_dependency(self~, from_pass: i64, to_pass: i64, target_id: u64, subresource: u32) {
        self.dependencies.push(PassDependency {
            from_pass: from_pass,
            to_pass: to_pass,
            target_id: target_id,
            subresource: subresource,
        });
    }

    pub fn validate(self^) -> ()!PlanValidationError {
        let ps = self.passes.as_slice();
        var i: i64 = 0;
        while i < ps.len() {
            let p = ps[i]^;
            let is_upload = p.desc.kind match {
                PassKind.AtlasUpload => { true }
                _ => { false }
            };
            let cols = p.desc.color_attachments.as_slice();
            if !is_upload && cols.len() == 0 {
                return .err(PlanValidationError.EmptyColorAttachments(p.desc.pass_id));
            }
            var c: i64 = 0;
            while c < cols.len() {
                validate_attachment(cols[c], p.desc.kind, p.is_borrowed_host_pass)!;
                c += 1;
            }
            p.desc.depth_stencil match {
                Option.None() => {}
                Option.Some(ds) => {
                    validate_attachment(ds, p.desc.kind, p.is_borrowed_host_pass)!;
                }
            };
            i += 1;
        }

        let deps = self.dependencies.as_slice();
        var d: i64 = 0;
        while d < deps.len() {
            let dep = deps[d];
            if dep.from_pass < 0 || dep.to_pass <= dep.from_pass || dep.to_pass >= ps.len() {
                return .err(PlanValidationError.InvalidDependencyOrder(d));
            }
            d += 1;
        }
        return ();
    }

    // Lower content-requirement pass plan for a specific GPU backend.
    // On WebGPU, maps DiscardPrevious -> Clear legally; on Vulkan/Metal, enables transient tile memory
    // when attachments discard without subsequent readers.
    pub fn lower_for_backend(self^, backend: TargetBackend) -> RenderPlan {
        var out = RenderPlan.new_for_target(
            self.root,
            self.surface,
            self.device,
            self.env_rev,
            self.output_seq
        );
        let ps = self.passes.as_slice();
        let supports_transient = backend match {
            TargetBackend.Vulkan => { true }
            TargetBackend.Metal => { true }
            _ => { false }
        };

        var i: i64 = 0;
        while i < ps.len() {
            let p = ps[i]^;
            var new_cols: Vec<AttachmentAccess> = Vec.new();
            let old_cols = p.desc.color_attachments.as_slice();
            var has_transient = false;
            var c: i64 = 0;
            while c < old_cols.len() {
                let lowered = lower_attachment_for_backend(old_cols[c], backend);
                if store_op_eq(lowered.store_op, AttachmentStoreOp.Discard) && !lowered.has_subsequent_reader {
                    has_transient = true;
                }
                new_cols.push(lowered);
                c += 1;
            }

            let new_ds = p.desc.depth_stencil match {
                Option.None() => { Option.<AttachmentAccess>.None() }
                Option.Some(ds) => {
                    let lds = lower_attachment_for_backend(ds, backend);
                    if store_op_eq(lds.store_op, AttachmentStoreOp.Discard) && !lds.has_subsequent_reader {
                        has_transient = true;
                    }
                    Option.<AttachmentAccess>.Some(lds)
                }
            };

            out.passes.push(RenderPassPlan {
                desc: PassDesc {
                    pass_id: p.desc.pass_id,
                    kind: p.desc.kind,
                    viewport: p.desc.viewport,
                    scissor: p.desc.scissor,
                    color_attachments: new_cols,
                    depth_stencil: new_ds,
                    batch_start: p.desc.batch_start,
                    batch_count: p.desc.batch_count,
                },
                is_borrowed_host_pass: p.is_borrowed_host_pass,
                allows_transient_memory: p.allows_transient_memory || (supports_transient && has_transient),
            });
            i += 1;
        }

        let deps = self.dependencies.as_slice();
        var d: i64 = 0;
        while d < deps.len() {
            out.dependencies.push(deps[d]);
            d += 1;
        }
        return out;
    }
}

// ============================================================================
// Part 2: Visibility Culling, State Batching & `PreparedFrame` (v0.6.2 §5.4, §6.1)
// ============================================================================

pub enum BatchKind {
    RectFill,
    RectStroke,
    GlyphRun,
    Line,
    ImageRect,
    ExternalSurface,
    CompositeGroup,
}

pub fn batch_kind_tag(k: BatchKind) -> u32 {
    k match {
        BatchKind.RectFill => { return 1u32; }
        BatchKind.RectStroke => { return 2u32; }
        BatchKind.GlyphRun => { return 3u32; }
        BatchKind.Line => { return 4u32; }
        BatchKind.ImageRect => { return 5u32; }
        BatchKind.ExternalSurface => { return 6u32; }
        BatchKind.CompositeGroup => { return 7u32; }
    };
}

pub fn batch_kind_eq(a: BatchKind, b: BatchKind) -> bool {
    return batch_kind_tag(a) == batch_kind_tag(b);
}

pub enum BlendMode {
    PremulSourceOver,
    OpaqueReplace,
}

pub fn blend_mode_tag(b: BlendMode) -> u64 {
    b match {
        BlendMode.PremulSourceOver => { return 1u64; }
        BlendMode.OpaqueReplace => { return 2u64; }
    };
}

pub fn blend_mode_eq(a: BlendMode, b: BlendMode) -> bool {
    return blend_mode_tag(a) == blend_mode_tag(b);
}

pub struct DrawBatch {
    pub kind: BatchKind,
    pub clip_px: zui_abi.RectI,
    pub blend: BlendMode,
    pub texture_id: u64,
    pub op_start: i64,
    pub instance_count: i64,
    pub bounds: zui_abi.RectF,
    pub isolation_depth: i32,
    pub is_opaque: bool,
}

pub struct PendingAtlasUpload {
    pub page_id: u64,
    pub page_gen: u64,
    pub x: i64,
    pub y: i64,
    pub w: i64,
    pub h: i64,
    pub format: PixelFormat,
    pub stride: i64,
    pub byte_len: i64,
}

pub enum PreparedStatus {
    Ready,
    NeedsUpload,
    NeedsPrepass,
    TargetIncompatible,
    IncompleteContent,
}

pub fn prepared_status_tag(s: PreparedStatus) -> u32 {
    s match {
        PreparedStatus.Ready => { return 1u32; }
        PreparedStatus.NeedsUpload => { return 2u32; }
        PreparedStatus.NeedsPrepass => { return 3u32; }
        PreparedStatus.TargetIncompatible => { return 4u32; }
        PreparedStatus.IncompleteContent => { return 5u32; }
    };
}

pub fn prepared_status_eq(a: PreparedStatus, b: PreparedStatus) -> bool {
    return prepared_status_tag(a) == prepared_status_tag(b);
}

pub struct PrepareOptions {
    pub root: zui_abi.RootId,
    pub surface: zui_abi.SurfaceId,
    pub device: zui_abi.DeviceId,
    pub env_rev: u64,
    pub output_seq: zui_abi.OutputSeq,
    pub viewport: zui_abi.RectF,
    pub scale: f64,
    pub target_id: u64,
    pub target_format: PixelFormat,
    pub authority: zui_abi.PassAuthority,
    pub preserve_scene_background: bool,
    pub clear_color: zui_abi.LinearRgba,
    pub incomplete_critical_content: bool,
}

impl PrepareOptions {
    pub fn standalone_window_with_env(
        root: zui_abi.RootId,
        surface: zui_abi.SurfaceId,
        device: zui_abi.DeviceId,
        env_rev: u64,
        viewport: zui_abi.RectF,
        scale: f64
    ) -> PrepareOptions {
        return PrepareOptions {
            root: root,
            surface: surface,
            device: device,
            env_rev: env_rev,
            output_seq: zui_abi.OutputSeq { seq: 1u64 },
            viewport: viewport,
            scale: scale,
            target_id: 1u64,
            target_format: PixelFormat.Bgra8UnormSrgb,
            authority: zui_abi.PassAuthority.FullFrameGraph,
            preserve_scene_background: false,
            clear_color: zui_abi.LinearRgba.from_straight(0.0f32, 0.0f32, 0.0f32, 1.0f32),
            incomplete_critical_content: false,
        };
    }

    pub fn standalone_window(
        root: zui_abi.RootId,
        surface: zui_abi.SurfaceId,
        device: zui_abi.DeviceId,
        viewport: zui_abi.RectF,
        scale: f64
    ) -> PrepareOptions {
        return PrepareOptions.standalone_window_with_env(root, surface, device, 1u64, viewport, scale);
    }

    pub fn borrowed_hud_with_env(
        root: zui_abi.RootId,
        surface: zui_abi.SurfaceId,
        device: zui_abi.DeviceId,
        env_rev: u64,
        viewport: zui_abi.RectF,
        scale: f64
    ) -> PrepareOptions {
        return PrepareOptions {
            root: root,
            surface: surface,
            device: device,
            env_rev: env_rev,
            output_seq: zui_abi.OutputSeq { seq: 1u64 },
            viewport: viewport,
            scale: scale,
            target_id: 1u64,
            target_format: PixelFormat.Rgba8UnormSrgb,
            authority: zui_abi.PassAuthority.BorrowedPass,
            preserve_scene_background: true,
            clear_color: zui_abi.LinearRgba.transparent(),
            incomplete_critical_content: false,
        };
    }

    pub fn borrowed_hud(
        root: zui_abi.RootId,
        surface: zui_abi.SurfaceId,
        device: zui_abi.DeviceId,
        viewport: zui_abi.RectF,
        scale: f64
    ) -> PrepareOptions {
        return PrepareOptions.borrowed_hud_with_env(root, surface, device, 1u64, viewport, scale);
    }
}

pub struct PreparedFrame {
    pub root: zui_abi.RootId,
    pub surface: zui_abi.SurfaceId,
    pub device: zui_abi.DeviceId,
    pub env_rev: u64,
    pub output_seq: zui_abi.OutputSeq,
    pub authority: zui_abi.PassAuthority,
    pub status: PreparedStatus,
    pub batches: Vec<DrawBatch>,
    pub passes: RenderPlan,
    pub pending_uploads: Vec<PendingAtlasUpload>,
    pub culled_ops: i64,
    pub total_draw_ops: i64,
    pub isolation_pass_count: i64,
    pub incomplete_critical_content: bool,
}

fn rect_i_eq(a: zui_abi.RectI, b: zui_abi.RectI) -> bool {
    return a.x == b.x && a.y == b.y && a.w == b.w && a.h == b.h;
}

fn can_merge_batch(
    prev: DrawBatch,
    kind: BatchKind,
    clip_px: zui_abi.RectI,
    blend: BlendMode,
    texture_id: u64,
    isolation_depth: i32,
    is_opaque: bool
) -> bool {
    // Only merge CONSECUTIVE compatible-state primitives. Never reorder across different
    // textures, clips, blend modes, or isolation groups (v0.6.2 §5.4).
    if !batch_kind_eq(prev.kind, kind) { return false; }
    if batch_kind_eq(kind, BatchKind.CompositeGroup) || batch_kind_eq(kind, BatchKind.ExternalSurface) {
        return false;
    }
    if !rect_i_eq(prev.clip_px, clip_px) { return false; }
    if !blend_mode_eq(prev.blend, blend) { return false; }
    if prev.texture_id != texture_id { return false; }
    if prev.isolation_depth != isolation_depth { return false; }
    if prev.is_opaque != is_opaque { return false; }
    return true;
}

fn emit_or_merge_batch(
    batches: Vec<DrawBatch>~,
    barrier_since_last: bool,
    kind: BatchKind,
    clip_px: zui_abi.RectI,
    blend: BlendMode,
    texture_id: u64,
    op_index: i64,
    instance_count: i64,
    world_bounds: zui_abi.RectF,
    isolation_depth: i32,
    is_opaque: bool
) {
    if !barrier_since_last && batches.len() > 0 {
        let last_idx = batches.len() - 1;
        let bs = batches.as_mut_slice();
        if can_merge_batch(bs[last_idx], kind, clip_px, blend, texture_id, isolation_depth, is_opaque) {
            bs[last_idx].instance_count = bs[last_idx].instance_count + instance_count;
            bs[last_idx].bounds = bs[last_idx].bounds.union_rect(world_bounds);
            return;
        }
    }
    batches.push(DrawBatch {
        kind: kind,
        clip_px: clip_px,
        blend: blend,
        texture_id: texture_id,
        op_start: op_index,
        instance_count: instance_count,
        bounds: world_bounds,
        isolation_depth: isolation_depth,
        is_opaque: is_opaque,
    });
}

fn glyph_run_world_bounds(list: zui_2d.DrawList^, run: zui_2d.GlyphRunOp, tx: zui_abi.Transform2D) -> zui_abi.RectF {
    let gs = list.glyphs.as_slice();
    let start = zui_abi.i64_max(0, run.glyph_start);
    let end = zui_abi.i64_min(gs.len(), run.glyph_start + run.glyph_count);
    if start >= end { return zui_abi.RectF.zero(); }
    var acc = zui_abi.RectF.zero();
    var i = start;
    while i < end {
        let g = gs[i];
        let gw = zui_abi.f64_max(1.0, zui_abi.f64_max(g.advance, f64(g.font_size_px)));
        let gh = zui_abi.f64_max(1.0, f64(g.font_size_px) * 1.25);
        let local = zui_abi.RectF.new(run.origin.x + g.x, run.origin.y + g.y - gh, gw, gh * 1.5);
        acc = acc.union_rect(tx.apply_rect_bounds(local));
        i += 1;
    }
    return acc;
}

pub fn prepare_frame(
    list: zui_2d.DrawList^,
    pending_uploads_in: [PendingAtlasUpload]^,
    opts: PrepareOptions
) -> PreparedFrame {
    var copied_uploads: Vec<PendingAtlasUpload> = Vec.new();
    var u: i64 = 0;
    while u < pending_uploads_in.len() {
        copied_uploads.push(pending_uploads_in[u]);
        u += 1;
    }

    if !pixel_format_is_color_renderable(opts.target_format) || opts.viewport.is_empty() {
        return PreparedFrame {
            root: opts.root,
            surface: opts.surface,
            device: opts.device,
            env_rev: opts.env_rev,
            output_seq: opts.output_seq,
            authority: opts.authority,
            status: PreparedStatus.TargetIncompatible,
            batches: Vec.new(),
            passes: RenderPlan.new_for_target(opts.root, opts.surface, opts.device, opts.env_rev, opts.output_seq),
            pending_uploads: copied_uploads,
            culled_ops: 0,
            total_draw_ops: 0,
            isolation_pass_count: 0,
            incomplete_critical_content: opts.incomplete_critical_content,
        };
    }

    let eff_scale = if opts.scale > 0.0 { opts.scale } else { 1.0 };
    let vp_px = zui_abi.snap_rect_physical(opts.viewport, eff_scale);

    var clip_world_stack: Vec<zui_abi.RectF> = Vec.new();
    clip_world_stack.push(opts.viewport);
    var clip_px_stack: Vec<zui_abi.RectI> = Vec.new();
    clip_px_stack.push(vp_px);
    var tx_stack: Vec<zui_abi.Transform2D> = Vec.new();
    tx_stack.push(zui_abi.Transform2D.identity());

    var iso_bounds_stack: Vec<zui_abi.RectF> = Vec.new();
    var iso_pass_bounds: Vec<zui_abi.RectF> = Vec.new();

    var batches: Vec<DrawBatch> = Vec.new();
    var culled_ops: i64 = 0;
    var total_draw_ops: i64 = 0;
    var isolation_depth: i32 = 0;
    var isolation_pass_count: i64 = 0;
    var barrier_since_last = false;

    let ops = list.ops.as_slice();
    var i: i64 = 0;
    while i < ops.len() {
        let active_clip_world = clip_world_stack.as_slice()[clip_world_stack.len() - 1];
        let active_clip_px = clip_px_stack.as_slice()[clip_px_stack.len() - 1];
        let active_tx = tx_stack.as_slice()[tx_stack.len() - 1];
        let op = ops[i];

        op match {
            zui_2d.DrawOp.FillRect(fop) => {
                total_draw_ops += 1;
                let wb = active_tx.apply_rect_bounds(fop.rect);
                if wb.intersect(active_clip_world).is_empty() {
                    culled_ops += 1;
                } else {
                    let opaque = fop.color.a >= 0.999f32 && fop.radii.is_zero();
                    let blend = if opaque { BlendMode.OpaqueReplace } else { BlendMode.PremulSourceOver };
                    emit_or_merge_batch(
                        batches~, barrier_since_last, BatchKind.RectFill, active_clip_px,
                        blend, 0u64, i, 1, wb, isolation_depth, opaque
                    );
                    barrier_since_last = false;
                }
            }
            zui_2d.DrawOp.StrokeRect(sop) => {
                total_draw_ops += 1;
                let wb = active_tx.apply_rect_bounds(sop.rect);
                if wb.intersect(active_clip_world).is_empty() {
                    culled_ops += 1;
                } else {
                    emit_or_merge_batch(
                        batches~, barrier_since_last, BatchKind.RectStroke, active_clip_px,
                        BlendMode.PremulSourceOver, 0u64, i, 1, wb, isolation_depth, false
                    );
                    barrier_since_last = false;
                }
            }
            zui_2d.DrawOp.GlyphRun(gop) => {
                total_draw_ops += 1;
                let wb = glyph_run_world_bounds(list, gop, active_tx);
                if wb.intersect(active_clip_world).is_empty() || gop.glyph_count <= 0 {
                    culled_ops += 1;
                } else {
                    emit_or_merge_batch(
                        batches~, barrier_since_last, BatchKind.GlyphRun, active_clip_px,
                        BlendMode.PremulSourceOver, 1u64, i, gop.glyph_count, wb, isolation_depth, false
                    );
                    barrier_since_last = false;
                }
            }
            zui_2d.DrawOp.Line(lop) => {
                total_draw_ops += 1;
                let wp0 = active_tx.apply_point(lop.p0);
                let wp1 = active_tx.apply_point(lop.p1);
                let pad = zui_abi.f64_max(1.0, lop.width);
                let wb = zui_abi.RectF.from_ltrb(
                    zui_abi.f64_min(wp0.x, wp1.x) - pad,
                    zui_abi.f64_min(wp0.y, wp1.y) - pad,
                    zui_abi.f64_max(wp0.x, wp1.x) + pad,
                    zui_abi.f64_max(wp0.y, wp1.y) + pad
                );
                if wb.intersect(active_clip_world).is_empty() {
                    culled_ops += 1;
                } else {
                    emit_or_merge_batch(
                        batches~, barrier_since_last, BatchKind.Line, active_clip_px,
                        BlendMode.PremulSourceOver, 0u64, i, 1, wb, isolation_depth, false
                    );
                    barrier_since_last = false;
                }
            }
            zui_2d.DrawOp.ImageRect(iop) => {
                total_draw_ops += 1;
                let wb = active_tx.apply_rect_bounds(iop.dst);
                if wb.intersect(active_clip_world).is_empty() {
                    culled_ops += 1;
                } else {
                    emit_or_merge_batch(
                        batches~, barrier_since_last, BatchKind.ImageRect, active_clip_px,
                        BlendMode.PremulSourceOver, iop.image_id, i, 1, wb, isolation_depth, false
                    );
                    barrier_since_last = false;
                }
            }
            zui_2d.DrawOp.ExternalSurface(eop) => {
                total_draw_ops += 1;
                let wb = active_tx.apply_rect_bounds(eop.dst);
                if wb.intersect(active_clip_world).is_empty() {
                    culled_ops += 1;
                } else {
                    emit_or_merge_batch(
                        batches~, barrier_since_last, BatchKind.ExternalSurface, active_clip_px,
                        BlendMode.PremulSourceOver, eop.surface.id, i, 1, wb, isolation_depth, false
                    );
                    barrier_since_last = false;
                }
            }
            zui_2d.DrawOp.PushClip(cop) => {
                let wc = active_tx.apply_rect_bounds(cop.rect);
                let next_world = active_clip_world.intersect(wc);
                let next_px = active_clip_px.intersect(zui_abi.snap_rect_physical(wc, eff_scale));
                clip_world_stack.push(next_world);
                clip_px_stack.push(next_px);
            }
            zui_2d.DrawOp.PopClip() => {
                if clip_world_stack.len() > 1 {
                    let _ = clip_world_stack.pop();
                    let _ = clip_px_stack.pop();
                }
            }
            zui_2d.DrawOp.PushTransform(t) => {
                tx_stack.push(active_tx.mul(t));
            }
            zui_2d.DrawOp.PopTransform() => {
                if tx_stack.len() > 1 {
                    let _ = tx_stack.pop();
                }
            }
            zui_2d.DrawOp.PushOpacityGroup(og) => {
                isolation_depth += 1;
                isolation_pass_count += 1;
                let gb = if og.bounds.is_empty() { active_clip_world } else { active_tx.apply_rect_bounds(og.bounds) };
                iso_bounds_stack.push(gb);
                iso_pass_bounds.push(gb);
                barrier_since_last = true;
            }
            zui_2d.DrawOp.PopOpacityGroup() => {
                if isolation_depth > 0 {
                    isolation_depth -= 1;
                }
                let gb = iso_bounds_stack.pop() match {
                    Option.None() => { active_clip_world }
                    Option.Some(r) => { r }
                };
                // Emit explicit CompositeGroup barrier batch so subsequent ops never merge across isolation!
                emit_or_merge_batch(
                    batches~, true, BatchKind.CompositeGroup, active_clip_px,
                    BlendMode.PremulSourceOver, u64(isolation_pass_count), i, 1, gb, isolation_depth, false
                );
                barrier_since_last = true;
            }
        };
        i += 1;
    }

    // Build RenderPlan according to host PassAuthority (v0.6.2 §6.1).
    var plan = RenderPlan.new_for_target(opts.root, opts.surface, opts.device, opts.env_rev, opts.output_seq);
    var status = PreparedStatus.Ready;

    let has_uploads = copied_uploads.len() > 0;
    let has_isolation = isolation_pass_count > 0;

    opts.authority match {
        zui_abi.PassAuthority.BorrowedPass => {
            // BorrowedPass cannot upload atlas pages, spawn offscreen prepasses, or clear/begin/end pass.
            if has_uploads {
                status = PreparedStatus.NeedsUpload;
            } else if has_isolation {
                status = PreparedStatus.NeedsPrepass;
            } else {
                var desc = PassDesc.new(1u64, PassKind.HudOverlay, opts.viewport, vp_px);
                desc.color_attachments.push(AttachmentAccess.preserved_hud_target(opts.target_id, opts.target_format));
                desc.batch_start = 0;
                desc.batch_count = batches.len();
                let _ = plan.add_pass(RenderPassPlan {
                    desc: desc,
                    is_borrowed_host_pass: true,
                    allows_transient_memory: false,
                });
                if opts.incomplete_critical_content {
                    status = PreparedStatus.IncompleteContent;
                }
            }
        }
        zui_abi.PassAuthority.PrepassAllowed => {
            var next_pass_id: u64 = 1u64;
            var upload_pass_idx: i64 = -1;
            if has_uploads {
                let udesc = PassDesc.new(next_pass_id, PassKind.AtlasUpload, opts.viewport, vp_px);
                upload_pass_idx = plan.add_pass(RenderPassPlan {
                    desc: udesc,
                    is_borrowed_host_pass: false,
                    allows_transient_memory: false,
                });
                next_pass_id += 1u64;
            }

            var iso_indices: Vec<i64> = Vec.new();
            let iso_bs = iso_pass_bounds.as_slice();
            var k: i64 = 0;
            while k < iso_bs.len() {
                let iso_target = 1000u64 + u64(k);
                var idesc = PassDesc.new(
                    next_pass_id,
                    PassKind.OffscreenIsolation,
                    iso_bs[k],
                    zui_abi.snap_rect_physical(iso_bs[k], eff_scale)
                );
                idesc.color_attachments.push(AttachmentAccess.cleared_color_target(
                    iso_target, PixelFormat.Rgba8UnormSrgb, zui_abi.LinearRgba.transparent(), true
                ));
                let idx = plan.add_pass(RenderPassPlan {
                    desc: idesc,
                    is_borrowed_host_pass: false,
                    allows_transient_memory: false,
                });
                if upload_pass_idx >= 0 {
                    plan.add_dependency(upload_pass_idx, idx, copied_uploads.as_slice()[0].page_id, 0u32);
                }
                iso_indices.push(idx);
                next_pass_id += 1u64;
                k += 1;
            }

            // Main pass preserves scene background if host owns the active scene pass.
            let main_kind = if opts.preserve_scene_background { PassKind.HudOverlay } else { PassKind.MainOpaque };
            var mdesc = PassDesc.new(next_pass_id, main_kind, opts.viewport, vp_px);
            if opts.preserve_scene_background {
                mdesc.color_attachments.push(AttachmentAccess.preserved_hud_target(opts.target_id, opts.target_format));
            } else {
                mdesc.color_attachments.push(AttachmentAccess.cleared_color_target(
                    opts.target_id, opts.target_format, opts.clear_color, true
                ));
            }
            mdesc.batch_start = 0;
            mdesc.batch_count = batches.len();
            let main_idx = plan.add_pass(RenderPassPlan {
                desc: mdesc,
                is_borrowed_host_pass: opts.preserve_scene_background,
                allows_transient_memory: false,
            });
            if upload_pass_idx >= 0 {
                plan.add_dependency(upload_pass_idx, main_idx, copied_uploads.as_slice()[0].page_id, 0u32);
            }
            let iso_is = iso_indices.as_slice();
            var m: i64 = 0;
            while m < iso_is.len() {
                plan.add_dependency(iso_is[m], main_idx, 1000u64 + u64(m), 0u32);
                m += 1;
            }
            if opts.incomplete_critical_content {
                status = PreparedStatus.IncompleteContent;
            }
        }
        zui_abi.PassAuthority.FullFrameGraph => {
            var next_pass_id: u64 = 1u64;
            var upload_pass_idx: i64 = -1;
            if has_uploads {
                let udesc = PassDesc.new(next_pass_id, PassKind.AtlasUpload, opts.viewport, vp_px);
                upload_pass_idx = plan.add_pass(RenderPassPlan {
                    desc: udesc,
                    is_borrowed_host_pass: false,
                    allows_transient_memory: false,
                });
                next_pass_id += 1u64;
            }

            var iso_indices: Vec<i64> = Vec.new();
            let iso_bs = iso_pass_bounds.as_slice();
            var k: i64 = 0;
            while k < iso_bs.len() {
                let iso_target = 1000u64 + u64(k);
                var idesc = PassDesc.new(
                    next_pass_id,
                    PassKind.OffscreenIsolation,
                    iso_bs[k],
                    zui_abi.snap_rect_physical(iso_bs[k], eff_scale)
                );
                idesc.color_attachments.push(AttachmentAccess.cleared_color_target(
                    iso_target, PixelFormat.Rgba8UnormSrgb, zui_abi.LinearRgba.transparent(), true
                ));
                let idx = plan.add_pass(RenderPassPlan {
                    desc: idesc,
                    is_borrowed_host_pass: false,
                    allows_transient_memory: false,
                });
                if upload_pass_idx >= 0 {
                    plan.add_dependency(upload_pass_idx, idx, copied_uploads.as_slice()[0].page_id, 0u32);
                }
                iso_indices.push(idx);
                next_pass_id += 1u64;
                k += 1;
            }

            let main_kind = if opts.preserve_scene_background { PassKind.HudOverlay } else { PassKind.MainOpaque };
            var mdesc = PassDesc.new(next_pass_id, main_kind, opts.viewport, vp_px);
            if opts.preserve_scene_background {
                mdesc.color_attachments.push(AttachmentAccess.preserved_hud_target(opts.target_id, opts.target_format));
            } else {
                mdesc.color_attachments.push(AttachmentAccess.cleared_color_target(
                    opts.target_id, opts.target_format, opts.clear_color, true
                ));
            }
            mdesc.batch_start = 0;
            mdesc.batch_count = batches.len();
            let main_idx = plan.add_pass(RenderPassPlan {
                desc: mdesc,
                is_borrowed_host_pass: false,
                allows_transient_memory: false,
            });
            if upload_pass_idx >= 0 {
                plan.add_dependency(upload_pass_idx, main_idx, copied_uploads.as_slice()[0].page_id, 0u32);
            }
            let iso_is = iso_indices.as_slice();
            var m: i64 = 0;
            while m < iso_is.len() {
                plan.add_dependency(iso_is[m], main_idx, 1000u64 + u64(m), 0u32);
                m += 1;
            }
            if opts.incomplete_critical_content {
                status = PreparedStatus.IncompleteContent;
            }
        }
    };

    return PreparedFrame {
        root: opts.root,
        surface: opts.surface,
        device: opts.device,
        env_rev: opts.env_rev,
        output_seq: opts.output_seq,
        authority: opts.authority,
        status: status,
        batches: batches,
        passes: plan,
        pending_uploads: copied_uploads,
        culled_ops: culled_ops,
        total_draw_ops: total_draw_ops,
        isolation_pass_count: isolation_pass_count,
        incomplete_critical_content: opts.incomplete_critical_content,
    };
}

// ============================================================================
// Part 3: Resource Lifecycle, Ticket Accounting, PipelineKey & WGSL Manifest (§5.4, §6.5)
// ============================================================================

pub enum ResourceKind {
    TextureAtlas,
    Pipeline,
    VertexBuffer,
    OffscreenTarget,
    ExternalImport,
}

pub struct ResourceLease {
    pub resource_id: u64,
    pub resource_gen: u64,
    pub device: zui_abi.DeviceId,
    pub kind: ResourceKind,
    pub active: bool,
}

pub enum TicketState {
    Pending,
    Submitted,
    DetachedPendingComplete,
    Completed,
    Discarded,
    DeviceLost,
}

pub fn ticket_state_tag(s: TicketState) -> u32 {
    s match {
        TicketState.Pending => { return 1u32; }
        TicketState.Submitted => { return 2u32; }
        TicketState.Completed => { return 3u32; }
        TicketState.Discarded => { return 4u32; }
        TicketState.DeviceLost => { return 5u32; }
        TicketState.DetachedPendingComplete => { return 6u32; }
    };
}

pub fn ticket_state_eq(a: TicketState, b: TicketState) -> bool {
    return ticket_state_tag(a) == ticket_state_tag(b);
}

pub fn max_ticket_slots() -> i64 {
    return 64;
}

pub fn recent_completed_capacity() -> i64 {
    return 16;
}

fn encode_ticket_id(slot_gen: u64, slot_idx: i64) -> u64 {
    return (slot_gen << 16u64) | (u64(slot_idx + 1) & 0xFFFFu64);
}

fn decode_ticket_slot(ticket_id: u64) -> i64 {
    let low = ticket_id & 0xFFFFu64;
    if low == 0u64 { return -1; }
    return i64(low - 1u64);
}

fn decode_ticket_gen(ticket_id: u64) -> u64 {
    return ticket_id >> 16u64;
}

pub struct FrameTicket {
    pub ticket_id: u64,
    pub slot_gen: u64,
    pub root: zui_abi.RootId,
    pub surface: zui_abi.SurfaceId,
    pub device: zui_abi.DeviceId,
    pub env_rev: u64,
    pub output_seq: zui_abi.OutputSeq,
    pub state: TicketState,
    pub is_late_receipt: bool,
}

pub struct TicketSlot {
    pub occupied: bool,
    pub slot_gen: u64,
    pub ticket: FrameTicket,
}

pub struct SurfaceAttachment {
    pub surface: zui_abi.SurfaceId,
    pub active: bool,
}

pub struct DeviceState {
    pub device: zui_abi.DeviceId,
    pub alive: bool,
    pub surfaces: Vec<SurfaceAttachment>,
    pub leases: Vec<ResourceLease>,
    pub ticket_slots: Vec<TicketSlot>,
    pub free_slots: Vec<i64>,
    pub recent_completed_tickets: Vec<u64>,
    pub recent_completed_head: i64,
    pub recent_retired: Vec<FrameTicket>,
    pub recent_retired_head: i64,
    pub total_completed_tickets: u64,
    pub total_discarded_tickets: u64,
    pub total_device_lost_tickets: u64,
    pub retired_late_frames: u64,
    pub next_resource_id: u64,
    pub next_ticket_id: u64,
}

impl DeviceState {
    pub fn new(device: zui_abi.DeviceId) -> DeviceState {
        return DeviceState {
            device: device,
            alive: device.is_valid(),
            surfaces: Vec.new(),
            leases: Vec.new(),
            ticket_slots: Vec.new(),
            free_slots: Vec.new(),
            recent_completed_tickets: Vec.new(),
            recent_completed_head: 0,
            recent_retired: Vec.new(),
            recent_retired_head: 0,
            total_completed_tickets: 0u64,
            total_discarded_tickets: 0u64,
            total_device_lost_tickets: 0u64,
            retired_late_frames: 0u64,
            next_resource_id: 1u64,
            next_ticket_id: 1u64,
        };
    }

    pub fn attach_surface(self~, surface: zui_abi.SurfaceId) {
        if !surface.is_valid() { return; }
        let ss = self.surfaces.as_mut_slice();
        var inactive_idx: i64 = -1;
        var i: i64 = 0;
        while i < ss.len() {
            if ss[i].surface.eq(surface) {
                ss[i].active = true;
                return;
            }
            if !ss[i].active && inactive_idx < 0 {
                inactive_idx = i;
            }
            i += 1;
        }
        if inactive_idx >= 0 {
            ss[inactive_idx] = SurfaceAttachment { surface: surface, active: true };
            return;
        }
        self.surfaces.push(SurfaceAttachment { surface: surface, active: true });
    }

    pub fn is_surface_attached(self^, surface: zui_abi.SurfaceId) -> bool {
        let ss = self.surfaces.as_slice();
        var i: i64 = 0;
        while i < ss.len() {
            if ss[i].surface.eq(surface) && ss[i].active {
                return true;
            }
            i += 1;
        }
        return false;
    }

    pub fn acquire_lease(self~, kind: ResourceKind) -> Option<ResourceLease> {
        if !self.alive {
            return Option.<ResourceLease>.None();
        }
        let rid = self.next_resource_id;
        self.next_resource_id += 1u64;
        let lease = ResourceLease {
            resource_id: rid,
            resource_gen: 1u64,
            device: self.device,
            kind: kind,
            active: true,
        };
        self.leases.push(lease);
        return Option.<ResourceLease>.Some(lease);
    }

    fn reclaim_slot(self~, slot_idx: i64) {
        if slot_idx < 0 || slot_idx >= self.ticket_slots.len() { return; }
        let slots = self.ticket_slots.as_mut_slice();
        if !slots[slot_idx].occupied { return; }
        slots[slot_idx].occupied = false;
        slots[slot_idx].slot_gen += 1u64;
        self.free_slots.push(slot_idx);
    }

    fn record_recent_completed(self~, ticket_id: u64) {
        let cap = recent_completed_capacity();
        if self.recent_completed_tickets.len() < cap {
            self.recent_completed_tickets.push(ticket_id);
        } else {
            let idx = self.recent_completed_head;
            let rs = self.recent_completed_tickets.as_mut_slice();
            rs[idx] = ticket_id;
            self.recent_completed_head = (idx + 1) % cap;
        }
    }

    fn record_recent_retired(self~, ticket: FrameTicket) {
        let cap = recent_completed_capacity();
        if self.recent_retired.len() < cap {
            self.recent_retired.push(ticket);
        } else {
            let idx = self.recent_retired_head;
            let rs = self.recent_retired.as_mut_slice();
            rs[idx] = ticket;
            self.recent_retired_head = (idx + 1) % cap;
        }
    }

    // v0.6.2 §6.5: Strict device/surface/env_rev validation before encoding or minting a FrameTicket.
    pub fn validate_render_plan(
        self^,
        plan: RenderPlan^,
        min_env_rev: u64
    ) -> ()!PlanValidationError {
        if !self.alive {
            return .err(PlanValidationError.DeviceLost);
        }
        if !plan.device.eq(self.device) {
            return .err(PlanValidationError.DeviceMismatch);
        }
        if !plan.surface.is_valid() || !self.is_surface_attached(plan.surface) {
            return .err(PlanValidationError.SurfaceDetached);
        }
        if min_env_rev > 0u64 && plan.env_rev < min_env_rev {
            return .err(PlanValidationError.StaleEnvRev);
        }
        plan.validate()!;
        return ();
    }

    pub fn begin_plan_ticket(
        self~,
        plan: RenderPlan^,
        min_env_rev: u64
    ) -> FrameTicket!PlanValidationError {
        self.validate_render_plan(plan, min_env_rev)!;
        self.begin_frame_ticket(plan.root, plan.surface, plan.env_rev, plan.output_seq) match {
            Option.Some(t) => { return t; }
            Option.None() => { return .err(PlanValidationError.InvalidTicket); }
        };
    }

    // O(1) generation-tagged bounded slot allocation (capped at max_ticket_slots()).
    pub fn begin_frame_ticket(
        self~,
        root: zui_abi.RootId,
        surface: zui_abi.SurfaceId,
        env_rev: u64,
        output_seq: zui_abi.OutputSeq
    ) -> Option<FrameTicket> {
        if !self.alive || !self.is_surface_attached(surface) {
            return Option.<FrameTicket>.None();
        }
        var slot_idx: i64 = -1;
        self.free_slots.pop() match {
            Option.Some(idx) => {
                slot_idx = idx;
            }
            Option.None() => {
                if self.ticket_slots.len() >= max_ticket_slots() {
                    return Option.<FrameTicket>.None();
                }
                slot_idx = self.ticket_slots.len();
            }
        };
        if self.next_ticket_id == 0u64 {
            self.next_ticket_id = 1u64;
        }
        let gen = self.next_ticket_id;
        self.next_ticket_id += 1u64;
        let tid = encode_ticket_id(gen, slot_idx);
        let ticket = FrameTicket {
            ticket_id: tid,
            slot_gen: gen,
            root: root,
            surface: surface,
            device: self.device,
            env_rev: env_rev,
            output_seq: output_seq,
            state: TicketState.Pending,
            is_late_receipt: false,
        };
        if slot_idx == self.ticket_slots.len() {
            self.ticket_slots.push(TicketSlot {
                occupied: true,
                slot_gen: gen,
                ticket: ticket,
            });
        } else {
            let slots = self.ticket_slots.as_mut_slice();
            slots[slot_idx].occupied = true;
            slots[slot_idx].slot_gen = gen;
            slots[slot_idx].ticket = ticket;
        }
        return Option.<FrameTicket>.Some(ticket);
    }

    // O(1) indexed ticket submission with strict generation & surface/device liveness check.
    pub fn submit_ticket(self~, ticket_id: u64) -> bool {
        if !self.alive { return false; }
        let slot_idx = decode_ticket_slot(ticket_id);
        if slot_idx < 0 || slot_idx >= self.ticket_slots.len() {
            return false;
        }
        let req_gen = decode_ticket_gen(ticket_id);
        let slot_copy = self.ticket_slots.as_slice()[slot_idx];
        if !slot_copy.occupied
            || slot_copy.slot_gen != req_gen
            || slot_copy.ticket.ticket_id != ticket_id
        {
            return false;
        }
        if !ticket_state_eq(slot_copy.ticket.state, TicketState.Pending) {
            return false;
        }
        if !slot_copy.ticket.device.eq(self.device) || !self.is_surface_attached(slot_copy.ticket.surface) {
            var discarded_t = slot_copy.ticket;
            discarded_t.state = TicketState.Discarded;
            self.reclaim_slot(slot_idx);
            self.record_recent_retired(discarded_t);
            self.total_discarded_tickets += 1u64;
            return false;
        }
        let slots = self.ticket_slots.as_mut_slice();
        slots[slot_idx].ticket.state = TicketState.Submitted;
        return true;
    }

    // O(1) indexed ticket completion with immediate slot reclamation.
    // Ownership of submitted GPU work (including detached-surface work in DetachedPendingComplete)
    // lives strictly in the bounded TicketSlot table (<= 64), completely decoupled from the 16-entry
    // diagnostic rings (recent_completed_tickets / recent_retired may overwrite freely).
    // Returns true ONLY if the ticket is live Submitted on an alive device and attached surface
    // (safe to publish spatial hit-testing); returns false on DetachedPendingComplete late retirement
    // (still accounting total_completed_tickets & retired_late_frames and freeing its slot) or on
    // duplicate/stale/unknown receipts without touching any live frame or double-counting (§6.5).
    pub fn complete_ticket(self~, ticket_id: u64) -> bool {
        let slot_idx = decode_ticket_slot(ticket_id);
        if slot_idx < 0 || slot_idx >= self.ticket_slots.len() {
            return false;
        }
        let req_gen = decode_ticket_gen(ticket_id);
        let slot_copy = self.ticket_slots.as_slice()[slot_idx];
        if !slot_copy.occupied
            || slot_copy.slot_gen != req_gen
            || slot_copy.ticket.ticket_id != ticket_id
        {
            return false;
        }
        if ticket_state_eq(slot_copy.ticket.state, TicketState.Submitted) {
            let still_live = self.alive
                && slot_copy.ticket.device.eq(self.device)
                && self.is_surface_attached(slot_copy.ticket.surface);
            var finished = slot_copy.ticket;
            finished.state = TicketState.Completed;
            if !still_live {
                finished.is_late_receipt = true;
                self.retired_late_frames += 1u64;
            }
            self.reclaim_slot(slot_idx);
            self.record_recent_completed(ticket_id);
            self.record_recent_retired(finished);
            self.total_completed_tickets += 1u64;
            return still_live;
        }
        if ticket_state_eq(slot_copy.ticket.state, TicketState.DetachedPendingComplete) {
            var finished = slot_copy.ticket;
            finished.state = TicketState.Completed;
            finished.is_late_receipt = true;
            self.reclaim_slot(slot_idx);
            self.record_recent_completed(ticket_id);
            self.record_recent_retired(finished);
            self.total_completed_tickets += 1u64;
            self.retired_late_frames += 1u64;
            return false;
        }
        // Unsubmitted Pending ticket cannot complete as GPU work.
        let mut_slots = self.ticket_slots.as_mut_slice();
        mut_slots[slot_idx].ticket.is_late_receipt = true;
        return false;
    }

    // v0.6.2 §6.5: Revoke acquisition for `surface`, immediately discard and reclaim unsubmitted
    // Pending candidates, and transition already-Submitted GPU work into DetachedPendingComplete
    // so it NEVER publishes to the surface yet retains bounded GPU slot ownership (enforcing
    // backpressure up to max_ticket_slots()) until complete_ticket() or on_device_lost() arrives.
    pub fn detach_surface(self~, surface: zui_abi.SurfaceId) -> i64 {
        let ss = self.surfaces.as_mut_slice();
        var i: i64 = 0;
        while i < ss.len() {
            if ss[i].surface.eq(surface) {
                ss[i].active = false;
            }
            i += 1;
        }
        var discarded: i64 = 0;
        var j: i64 = 0;
        while j < self.ticket_slots.len() {
            let slot_copy = self.ticket_slots.as_slice()[j];
            if slot_copy.occupied && slot_copy.ticket.surface.eq(surface) {
                if ticket_state_eq(slot_copy.ticket.state, TicketState.Pending) {
                    var retired_t = slot_copy.ticket;
                    retired_t.state = TicketState.Discarded;
                    self.reclaim_slot(j);
                    self.record_recent_retired(retired_t);
                    self.total_discarded_tickets += 1u64;
                    discarded += 1;
                } else if ticket_state_eq(slot_copy.ticket.state, TicketState.Submitted) {
                    let mut_slots = self.ticket_slots.as_mut_slice();
                    mut_slots[j].ticket.state = TicketState.DetachedPendingComplete;
                    mut_slots[j].ticket.is_late_receipt = true;
                }
            }
            j += 1;
        }
        return discarded;
    }

    // v0.6.2 §6.5: Immediately invalidate all resources/pipelines/atlas pages and in-flight
    // (Pending, Submitted, and DetachedPendingComplete) tickets for `lost_device` WITHOUT
    // waiting for GPU completion fences, reclaiming all bounded slots.
    pub fn on_device_lost(self~, lost_device: zui_abi.DeviceId) -> i64 {
        if !self.device.eq(lost_device) {
            return 0;
        }
        self.alive = false;
        var retired: i64 = 0;
        var i: i64 = 0;
        while i < self.leases.len() {
            let ls = self.leases.as_mut_slice();
            if ls[i].active {
                ls[i].active = false;
                retired += 1;
            }
            i += 1;
        }
        var j: i64 = 0;
        while j < self.ticket_slots.len() {
            let slot_copy = self.ticket_slots.as_slice()[j];
            if slot_copy.occupied {
                if ticket_state_eq(slot_copy.ticket.state, TicketState.Pending)
                    || ticket_state_eq(slot_copy.ticket.state, TicketState.Submitted)
                    || ticket_state_eq(slot_copy.ticket.state, TicketState.DetachedPendingComplete)
                {
                    var retired_t = slot_copy.ticket;
                    retired_t.state = TicketState.DeviceLost;
                    self.reclaim_slot(j);
                    self.record_recent_retired(retired_t);
                    self.total_device_lost_tickets += 1u64;
                    retired += 1;
                }
            }
            j += 1;
        }
        return retired;
    }

    pub fn active_lease_count(self^) -> i64 {
        let ls = self.leases.as_slice();
        var n: i64 = 0;
        var i: i64 = 0;
        while i < ls.len() {
            if ls[i].active { n += 1; }
            i += 1;
        }
        return n;
    }

    // Number of currently occupied slots in the bounded ticket table (0 when in_flight_count() == 0).
    pub fn active_slot_count(self^) -> i64 {
        let slots = self.ticket_slots.as_slice();
        var n: i64 = 0;
        var i: i64 = 0;
        while i < slots.len() {
            if slots[i].occupied { n += 1; }
            i += 1;
        }
        return n;
    }

    // Physical length of the reusable slot table (strictly bounded <= max_ticket_slots()).
    pub fn ticket_table_len(self^) -> i64 {
        return self.ticket_slots.len();
    }

    // Number of detached-surface submitted tickets still retaining bounded GPU ownership slots
    // while awaiting late GPU completion or device loss.
    pub fn pending_retire_count(self^) -> i64 {
        let slots = self.ticket_slots.as_slice();
        var n: i64 = 0;
        var i: i64 = 0;
        while i < slots.len() {
            if slots[i].occupied && ticket_state_eq(slots[i].ticket.state, TicketState.DetachedPendingComplete) {
                n += 1;
            }
            i += 1;
        }
        return n;
    }

    // Number of currently live in-flight (Pending, Submitted, or DetachedPendingComplete) tickets.
    pub fn in_flight_count(self^) -> i64 {
        let slots = self.ticket_slots.as_slice();
        var n: i64 = 0;
        var i: i64 = 0;
        while i < slots.len() {
            if slots[i].occupied {
                if ticket_state_eq(slots[i].ticket.state, TicketState.Pending)
                    || ticket_state_eq(slots[i].ticket.state, TicketState.Submitted)
                    || ticket_state_eq(slots[i].ticket.state, TicketState.DetachedPendingComplete)
                {
                    n += 1;
                }
            }
            i += 1;
        }
        return n;
    }

    pub fn count_tickets_in_state(self^, state: TicketState) -> i64 {
        return state match {
            TicketState.Pending => {
                let slots = self.ticket_slots.as_slice();
                var n: i64 = 0;
                var i: i64 = 0;
                while i < slots.len() {
                    if slots[i].occupied && ticket_state_eq(slots[i].ticket.state, TicketState.Pending) {
                        n += 1;
                    }
                    i += 1;
                }
                n
            }
            TicketState.Submitted => {
                let slots = self.ticket_slots.as_slice();
                var n: i64 = 0;
                var i: i64 = 0;
                while i < slots.len() {
                    if slots[i].occupied && ticket_state_eq(slots[i].ticket.state, TicketState.Submitted) {
                        n += 1;
                    }
                    i += 1;
                }
                n
            }
            TicketState.DetachedPendingComplete => { self.pending_retire_count() }
            TicketState.Completed => { i64(self.total_completed_tickets) }
            TicketState.Discarded => { i64(self.total_discarded_tickets) }
            TicketState.DeviceLost => { i64(self.total_device_lost_tickets) }
        };
    }

    // O(1) lookup for live tickets via direct slot index, falling back to bounded recent_retired (<= 16).
    pub fn get_ticket(self^, ticket_id: u64) -> Option<FrameTicket> {
        let slot_idx = decode_ticket_slot(ticket_id);
        if slot_idx >= 0 && slot_idx < self.ticket_slots.len() {
            let req_gen = decode_ticket_gen(ticket_id);
            let slot = self.ticket_slots.as_slice()[slot_idx];
            if slot.occupied && slot.slot_gen == req_gen && slot.ticket.ticket_id == ticket_id {
                return Option.<FrameTicket>.Some(slot.ticket);
            }
        }
        let rs = self.recent_retired.as_slice();
        var i: i64 = 0;
        while i < rs.len() {
            if rs[i].ticket_id == ticket_id {
                return Option.<FrameTicket>.Some(rs[i]);
            }
            i += 1;
        }
        return Option.<FrameTicket>.None();
    }
}

// ----------------------------------------------------------------------------
// PipelineKey (v0.6.2 §5.4: ONLY pipeline-affecting state, NEVER color/radius/offset!)
// ----------------------------------------------------------------------------

pub enum ShaderEntry {
    RectSdf,
    GlyphQuad,
    ImageQuad,
    CompositeGroup,
}

pub fn shader_entry_tag(e: ShaderEntry) -> u64 {
    e match {
        ShaderEntry.RectSdf => { return 1u64; }
        ShaderEntry.GlyphQuad => { return 2u64; }
        ShaderEntry.ImageQuad => { return 3u64; }
        ShaderEntry.CompositeGroup => { return 4u64; }
    };
}

pub fn shader_entry_eq(a: ShaderEntry, b: ShaderEntry) -> bool {
    return shader_entry_tag(a) == shader_entry_tag(b);
}

pub enum VertexLayoutKind {
    RectInstanceV1,
    GlyphInstanceV1,
    ImageInstanceV1,
    CompositeQuadV1,
}

pub fn vertex_layout_tag(v: VertexLayoutKind) -> u64 {
    v match {
        VertexLayoutKind.RectInstanceV1 => { return 1u64; }
        VertexLayoutKind.GlyphInstanceV1 => { return 2u64; }
        VertexLayoutKind.ImageInstanceV1 => { return 3u64; }
        VertexLayoutKind.CompositeQuadV1 => { return 4u64; }
    };
}

pub struct PipelineKey {
    pub shader: ShaderEntry,
    pub vertex_layout: VertexLayoutKind,
    pub color_format: PixelFormat,
    pub depth_stencil_format: Option<PixelFormat>,
    pub blend: BlendMode,
    pub sample_count: u8,
}

impl PipelineKey {
    pub fn eq(self^, other: PipelineKey) -> bool {
        let ds_eq = self.depth_stencil_format match {
            Option.None() => {
                other.depth_stencil_format match {
                    Option.None() => { true }
                    Option.Some(_) => { false }
                }
            }
            Option.Some(a) => {
                other.depth_stencil_format match {
                    Option.None() => { false }
                    Option.Some(b) => { pixel_format_eq(a, b) }
                }
            }
        };
        return shader_entry_eq(self.shader, other.shader)
            && vertex_layout_tag(self.vertex_layout) == vertex_layout_tag(other.vertex_layout)
            && pixel_format_eq(self.color_format, other.color_format)
            && ds_eq
            && blend_mode_eq(self.blend, other.blend)
            && self.sample_count == other.sample_count;
    }

    pub fn hash_u64(self^) -> u64 {
        var h: u64 = 14695981039346656037u64;
        h = (h |^ shader_entry_tag(self.shader)) *% 1099511628211u64;
        h = (h |^ vertex_layout_tag(self.vertex_layout)) *% 1099511628211u64;
        h = (h |^ pixel_format_tag(self.color_format)) *% 1099511628211u64;
        let ds_tag = self.depth_stencil_format match {
            Option.None() => { 0u64 }
            Option.Some(f) => { pixel_format_tag(f) }
        };
        h = (h |^ ds_tag) *% 1099511628211u64;
        h = (h |^ blend_mode_tag(self.blend)) *% 1099511628211u64;
        h = (h |^ u64(self.sample_count)) *% 1099511628211u64;
        return h;
    }
}

// ----------------------------------------------------------------------------
// Offline WGSL Shader Reflection Manifest (v0.6.2 §5.4: rejects swapped same-type fields!)
// ----------------------------------------------------------------------------

pub enum WgslFieldType {
    F32,
    Vec2F,
    Vec4F,
    U32,
    I32,
    Mat3x3F,
    Texture2D,
    Sampler,
}

pub fn wgsl_field_type_tag(t: WgslFieldType) -> u32 {
    t match {
        WgslFieldType.F32 => { return 1u32; }
        WgslFieldType.Vec2F => { return 2u32; }
        WgslFieldType.Vec4F => { return 3u32; }
        WgslFieldType.U32 => { return 4u32; }
        WgslFieldType.I32 => { return 5u32; }
        WgslFieldType.Mat3x3F => { return 6u32; }
        WgslFieldType.Texture2D => { return 7u32; }
        WgslFieldType.Sampler => { return 8u32; }
    };
}

pub fn wgsl_field_type_eq(a: WgslFieldType, b: WgslFieldType) -> bool {
    return wgsl_field_type_tag(a) == wgsl_field_type_tag(b);
}

pub struct ShaderBindingField {
    pub binding_slot: u32,
    pub location: u32,
    pub semantic_name: Vec<u8>,
    pub field_type: WgslFieldType,
    pub offset: u32,
    pub size: u32,
    pub align: u32,
}

fn copy_bytes(src: [u8]^) -> Vec<u8> {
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
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

impl ShaderBindingField {
    pub fn new(
        binding_slot: u32,
        location: u32,
        semantic_name: [u8]^,
        field_type: WgslFieldType,
        offset: u32,
        size: u32,
        align: u32
    ) -> ShaderBindingField {
        return ShaderBindingField {
            binding_slot: binding_slot,
            location: location,
            semantic_name: copy_bytes(semantic_name),
            field_type: field_type,
            offset: offset,
            size: size,
            align: align,
        };
    }
}

pub struct ShaderManifest {
    pub entry: ShaderEntry,
    pub stride: u32,
    pub struct_align: u32,
    pub fields: Vec<ShaderBindingField>,
}

pub enum ManifestMismatch {
    EntryMismatch,
    StrideMismatch,
    AlignMismatch,
    FieldCountMismatch,
    FieldSlotMismatch(i64),
    FieldLocationMismatch(i64),
    FieldSemanticMismatch(i64),
    FieldTypeMismatch(i64),
    FieldOffsetMismatch(i64),
    FieldSizeMismatch(i64),
    FieldAlignMismatch(i64),
    UnalignedOffset(i64),
    OverlappingFields(i64),
}

// Built-in WGSL reflection manifests for the four core ZUI primitives.
pub fn manifest_rect_sdf() -> ShaderManifest {
    var fields: Vec<ShaderBindingField> = Vec.new();
    fields.push(ShaderBindingField.new(0u32, 0u32, "bounds", WgslFieldType.Vec4F, 0u32, 16u32, 16u32));
    fields.push(ShaderBindingField.new(0u32, 1u32, "radii", WgslFieldType.Vec4F, 16u32, 16u32, 16u32));
    fields.push(ShaderBindingField.new(0u32, 2u32, "color", WgslFieldType.Vec4F, 32u32, 16u32, 16u32));
    fields.push(ShaderBindingField.new(0u32, 3u32, "stroke_width", WgslFieldType.F32, 48u32, 4u32, 4u32));
    fields.push(ShaderBindingField.new(0u32, 4u32, "flags", WgslFieldType.U32, 52u32, 4u32, 4u32));
    return ShaderManifest {
        entry: ShaderEntry.RectSdf,
        stride: 64u32,
        struct_align: 16u32,
        fields: fields,
    };
}

pub fn manifest_glyph_quad() -> ShaderManifest {
    var fields: Vec<ShaderBindingField> = Vec.new();
    fields.push(ShaderBindingField.new(0u32, 0u32, "dst_rect", WgslFieldType.Vec4F, 0u32, 16u32, 16u32));
    fields.push(ShaderBindingField.new(0u32, 1u32, "uv_rect", WgslFieldType.Vec4F, 16u32, 16u32, 16u32));
    fields.push(ShaderBindingField.new(0u32, 2u32, "color", WgslFieldType.Vec4F, 32u32, 16u32, 16u32));
    fields.push(ShaderBindingField.new(0u32, 3u32, "atlas_page", WgslFieldType.U32, 48u32, 4u32, 4u32));
    fields.push(ShaderBindingField.new(0u32, 4u32, "flags", WgslFieldType.U32, 52u32, 4u32, 4u32));
    return ShaderManifest {
        entry: ShaderEntry.GlyphQuad,
        stride: 64u32,
        struct_align: 16u32,
        fields: fields,
    };
}

pub fn manifest_image_quad() -> ShaderManifest {
    var fields: Vec<ShaderBindingField> = Vec.new();
    fields.push(ShaderBindingField.new(0u32, 0u32, "dst_rect", WgslFieldType.Vec4F, 0u32, 16u32, 16u32));
    fields.push(ShaderBindingField.new(0u32, 1u32, "uv_rect", WgslFieldType.Vec4F, 16u32, 16u32, 16u32));
    fields.push(ShaderBindingField.new(0u32, 2u32, "tint", WgslFieldType.Vec4F, 32u32, 16u32, 16u32));
    fields.push(ShaderBindingField.new(0u32, 3u32, "flags", WgslFieldType.U32, 48u32, 4u32, 4u32));
    return ShaderManifest {
        entry: ShaderEntry.ImageQuad,
        stride: 64u32,
        struct_align: 16u32,
        fields: fields,
    };
}

pub fn manifest_composite_group() -> ShaderManifest {
    var fields: Vec<ShaderBindingField> = Vec.new();
    fields.push(ShaderBindingField.new(0u32, 0u32, "dst_rect", WgslFieldType.Vec4F, 0u32, 16u32, 16u32));
    fields.push(ShaderBindingField.new(0u32, 1u32, "uv_rect", WgslFieldType.Vec4F, 16u32, 16u32, 16u32));
    fields.push(ShaderBindingField.new(0u32, 2u32, "opacity", WgslFieldType.F32, 32u32, 4u32, 4u32));
    fields.push(ShaderBindingField.new(0u32, 3u32, "flags", WgslFieldType.U32, 36u32, 4u32, 4u32));
    return ShaderManifest {
        entry: ShaderEntry.CompositeGroup,
        stride: 48u32,
        struct_align: 16u32,
        fields: fields,
    };
}

pub fn validate_manifest_layout(manifest: ShaderManifest^) -> ()!ManifestMismatch {
    if manifest.struct_align == 0u32 || (manifest.stride % manifest.struct_align) != 0u32 {
        return .err(ManifestMismatch.AlignMismatch);
    }
    let fs = manifest.fields.as_slice();
    var prev_end: u32 = 0u32;
    var i: i64 = 0;
    while i < fs.len() {
        let f = fs[i]^;
        if f.align == 0u32 || (f.offset % f.align) != 0u32 {
            return .err(ManifestMismatch.UnalignedOffset(i));
        }
        if f.offset < prev_end {
            return .err(ManifestMismatch.OverlappingFields(i));
        }
        prev_end = f.offset + f.size;
        if prev_end > manifest.stride {
            return .err(ManifestMismatch.StrideMismatch);
        }
        i += 1;
    }
    return ();
}

// Strict WGSL reflection verification (v0.6.2 §5.4):
// Checks entry, stride, alignment, slot, location, exact semantic name, field type, offset,
// size, and alignment. Explicitly rejects swapped same-type fields (e.g. bounds <-> radii)!
pub fn verify_manifest_compatibility(
    expected: ShaderManifest^,
    candidate: ShaderManifest^
) -> ()!ManifestMismatch {
    validate_manifest_layout(expected)!;
    validate_manifest_layout(candidate)!;
    if !shader_entry_eq(expected.entry, candidate.entry) {
        return .err(ManifestMismatch.EntryMismatch);
    }
    if expected.stride != candidate.stride {
        return .err(ManifestMismatch.StrideMismatch);
    }
    if expected.struct_align != candidate.struct_align {
        return .err(ManifestMismatch.AlignMismatch);
    }
    let ef = expected.fields.as_slice();
    let cf = candidate.fields.as_slice();
    if ef.len() != cf.len() {
        return .err(ManifestMismatch.FieldCountMismatch);
    }
    var i: i64 = 0;
    while i < ef.len() {
        let a = ef[i]^;
        let b = cf[i]^;
        if a.binding_slot != b.binding_slot {
            return .err(ManifestMismatch.FieldSlotMismatch(i));
        }
        if a.location != b.location {
            return .err(ManifestMismatch.FieldLocationMismatch(i));
        }
        if !bytes_eq(a.semantic_name.as_slice(), b.semantic_name.as_slice()) {
            return .err(ManifestMismatch.FieldSemanticMismatch(i));
        }
        if !wgsl_field_type_eq(a.field_type, b.field_type) {
            return .err(ManifestMismatch.FieldTypeMismatch(i));
        }
        if a.offset != b.offset {
            return .err(ManifestMismatch.FieldOffsetMismatch(i));
        }
        if a.size != b.size {
            return .err(ManifestMismatch.FieldSizeMismatch(i));
        }
        if a.align != b.align {
            return .err(ManifestMismatch.FieldAlignMismatch(i));
        }
        i += 1;
    }
    return ();
}

// ============================================================================
// Part 5: Shared GPU Packed Instance ABI (RectInstanceV1 & GlyphInstanceV1 = 64B)
// Matches `manifest_rect_sdf()` and `manifest_glyph_quad()` byte-for-byte.
// ============================================================================

pub fn gpu_rect_instance_stride() -> u32 { return 64u32; }
pub fn gpu_rect_instance_align() -> u32 { return 16u32; }
pub fn gpu_glyph_instance_stride() -> u32 { return 64u32; }
pub fn gpu_glyph_instance_align() -> u32 { return 16u32; }
pub fn gpu_glyph_degraded_atlas_page() -> u32 { return 4294967295u32; } // 0xFFFFFFFFu

pub fn host_is_little_endian() -> bool {
    var probe: u32 = 1u32;
    trust {
        return (probe.^&.cast.<u8>()).* == 1u8;
    }
}

pub fn f32_to_le_bits(v: f32) -> u32 {
    var x = v;
    trust {
        return (x.^&.cast.<u32>()).*;
    }
}

pub fn f32_from_le_bits(bits: u32) -> f32 {
    var b = bits;
    trust {
        return (b.^&.cast.<f32>()).*;
    }
}

fn push_u32_le(out: Vec<u8>~, v: u32) {
    out.push(u8(v & 255u32));
    out.push(u8((v >> 8u32) & 255u32));
    out.push(u8((v >> 16u32) & 255u32));
    out.push(u8((v >> 24u32) & 255u32));
}

fn push_f32_le(out: Vec<u8>~, v: f32) {
    push_u32_le(out, f32_to_le_bits(v));
}

pub fn read_packed_u32_le(buf: [u8]^, off: i64) -> u32 {
    return u32(buf[off])
        | (u32(buf[off + 1]) << 8u32)
        | (u32(buf[off + 2]) << 16u32)
        | (u32(buf[off + 3]) << 24u32);
}

pub fn read_packed_f32_le(buf: [u8]^, off: i64) -> f32 {
    return f32_from_le_bits(read_packed_u32_le(buf, off));
}

// 64-byte #[align(16)] GPU instance matching `manifest_rect_sdf()` & C11/GLSL 450/WGSL byte-for-byte:
//   offset  0 (16B): vec4  bounds       (x, y, w, h in physical px)
//   offset 16 (16B): vec4  radii        (tl, tr, br, bl in physical px)
//   offset 32 (16B): vec4  color        (premultiplied RGBA)
//   offset 48 ( 4B): float stroke_width (0 = fill, >0 = stroke px)
//   offset 52 ( 4B): uint  flags
//   offset 56 ( 8B): explicit zero-initialized padding (u32 _pad0, u32 _pad1)
//
// Keeping explicit `_pad0`/`_pad1` guarantees all 64 bytes are deterministically initialized
// for direct little-endian `memcpy` into mapped GPU vertex buffers (verified by `verify_gpu_instance_abi_layout()`).
#[align(16)]
pub struct GpuRectInstanceV1 {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
    pub radius_tl: f32,
    pub radius_tr: f32,
    pub radius_br: f32,
    pub radius_bl: f32,
    pub color_r: f32,
    pub color_g: f32,
    pub color_b: f32,
    pub color_a: f32,
    pub stroke_width: f32,
    pub flags: u32,
    pub _pad0: u32,
    pub _pad1: u32,
}

impl GpuRectInstanceV1 {
    pub fn from_rect(
        rect_px: zui_abi.RectF,
        radii_px: zui_abi.CornerRadiiF,
        premul_color: zui_abi.LinearRgba,
        stroke_width_px: f32,
        flags: u32
    ) -> GpuRectInstanceV1 {
        return GpuRectInstanceV1 {
            x: f32(rect_px.x),
            y: f32(rect_px.y),
            w: f32(rect_px.w),
            h: f32(rect_px.h),
            radius_tl: f32(radii_px.tl),
            radius_tr: f32(radii_px.tr),
            radius_br: f32(radii_px.br),
            radius_bl: f32(radii_px.bl),
            color_r: premul_color.r,
            color_g: premul_color.g,
            color_b: premul_color.b,
            color_a: premul_color.a,
            stroke_width: stroke_width_px,
            flags: flags,
            _pad0: 0u32,
            _pad1: 0u32,
        };
    }

    pub fn packed_manifest() -> ShaderManifest {
        return manifest_rect_sdf();
    }
}

// 64-byte #[align(16)] GPU instance matching `manifest_glyph_quad()` & `shaders/zui_glyph_quad.vert` byte-for-byte:
//   location 0, offset  0 (16B): vec4 dst_rect   (x, y, w, h in physical px)
//   location 1, offset 16 (16B): vec4 uv_rect    (u0, v0, u1, v1 in atlas UV)
//   location 2, offset 32 (16B): vec4 color      (premultiplied tint RGBA)
//   location 3, offset 48 ( 4B): uint atlas_page (page index; 0xFFFFFFFFu = degraded fallback box)
//   location 4, offset 52 ( 4B): uint flags      (bit 0 = degraded fallback box)
//   padding,    offset 56 ( 8B): explicit zero-initialized u32 _pad0, u32 _pad1 (64B stride, 16B align)
//
// With ZIL #[align(16)] (#346) + explicit zeroed `_pad0`/`_pad1`, little-endian GPU backends may
// directly `memcpy` slices of `GpuRectInstanceV1` / `GpuGlyphInstanceV1` after explicitly asserting
// `verify_gpu_instance_abi_layout()`. `pack_*_instance_bytes()` remains the reference LE serializer.
#[align(16)]
pub struct GpuGlyphInstanceV1 {
    pub dst_x: f32,
    pub dst_y: f32,
    pub dst_w: f32,
    pub dst_h: f32,
    pub uv_x0: f32,
    pub uv_y0: f32,
    pub uv_x1: f32,
    pub uv_y1: f32,
    pub color_r: f32,
    pub color_g: f32,
    pub color_b: f32,
    pub color_a: f32,
    pub atlas_page: u32,
    pub flags: u32,
    pub _pad0: u32,
    pub _pad1: u32,
}

// Runtime ABI guard: verifies little-endian byte order, 64-byte element stride, and 16-byte
// alignment for both `GpuRectInstanceV1` and `GpuGlyphInstanceV1` before direct GPU `memcpy`.
pub fn verify_gpu_instance_abi_layout() -> bool {
    if !host_is_little_endian() {
        return false;
    }
    let zero_r = GpuRectInstanceV1 {
        x: 0.0f32, y: 0.0f32, w: 0.0f32, h: 0.0f32,
        radius_tl: 0.0f32, radius_tr: 0.0f32, radius_br: 0.0f32, radius_bl: 0.0f32,
        color_r: 0.0f32, color_g: 0.0f32, color_b: 0.0f32, color_a: 0.0f32,
        stroke_width: 0.0f32, flags: 0u32, _pad0: 0u32, _pad1: 0u32,
    };
    let zero_g = GpuGlyphInstanceV1 {
        dst_x: 0.0f32, dst_y: 0.0f32, dst_w: 0.0f32, dst_h: 0.0f32,
        uv_x0: 0.0f32, uv_y0: 0.0f32, uv_x1: 0.0f32, uv_y1: 0.0f32,
        color_r: 0.0f32, color_g: 0.0f32, color_b: 0.0f32, color_a: 0.0f32,
        atlas_page: 0u32, flags: 0u32, _pad0: 0u32, _pad1: 0u32,
    };
    var rs: [GpuRectInstanceV1; 2] = [zero_r, zero_r];
    var gs: [GpuGlyphInstanceV1; 2] = [zero_g, zero_g];
    var ra0: u64 = 0u64;
    var ra1: u64 = 0u64;
    var ga0: u64 = 0u64;
    var ga1: u64 = 0u64;
    trust {
        var rp0 = rs[0].^&;
        var rp1 = rs[1].^&;
        ra0 = (rp0.^&.cast.<u64>()).*;
        ra1 = (rp1.^&.cast.<u64>()).*;
        var gp0 = gs[0].^&;
        var gp1 = gs[1].^&;
        ga0 = (gp0.^&.cast.<u64>()).*;
        ga1 = (gp1.^&.cast.<u64>()).*;
    }
    if (ra0 & 15u64) != 0u64 || (ra1 - ra0) != 64u64 {
        return false;
    }
    if (ga0 & 15u64) != 0u64 || (ga1 - ga0) != 64u64 {
        return false;
    }
    return true;
}

impl GpuGlyphInstanceV1 {
    pub fn new(
        dst_rect_px: zui_abi.RectF,
        uv_x0: f32,
        uv_y0: f32,
        uv_x1: f32,
        uv_y1: f32,
        premul_color: zui_abi.LinearRgba,
        atlas_page: u32,
        flags: u32
    ) -> GpuGlyphInstanceV1 {
        return GpuGlyphInstanceV1 {
            dst_x: f32(dst_rect_px.x),
            dst_y: f32(dst_rect_px.y),
            dst_w: f32(dst_rect_px.w),
            dst_h: f32(dst_rect_px.h),
            uv_x0: uv_x0,
            uv_y0: uv_y0,
            uv_x1: uv_x1,
            uv_y1: uv_y1,
            color_r: premul_color.r,
            color_g: premul_color.g,
            color_b: premul_color.b,
            color_a: premul_color.a,
            atlas_page: atlas_page,
            flags: flags,
            _pad0: 0u32,
            _pad1: 0u32,
        };
    }

    pub fn degraded_fallback(dst_rect_px: zui_abi.RectF, premul_color: zui_abi.LinearRgba) -> GpuGlyphInstanceV1 {
        return GpuGlyphInstanceV1.new(
            dst_rect_px,
            0.0f32, 0.0f32, 1.0f32, 1.0f32,
            premul_color,
            gpu_glyph_degraded_atlas_page(),
            1u32,
        );
    }

    pub fn packed_manifest() -> ShaderManifest {
        return manifest_glyph_quad();
    }
}

pub fn pack_rect_instance_bytes(inst: GpuRectInstanceV1, out: Vec<u8>~) {
    let _ = out.reserve(64);
    // offset 0: bounds (16B)
    push_f32_le(out, inst.x);
    push_f32_le(out, inst.y);
    push_f32_le(out, inst.w);
    push_f32_le(out, inst.h);
    // offset 16: radii (16B)
    push_f32_le(out, inst.radius_tl);
    push_f32_le(out, inst.radius_tr);
    push_f32_le(out, inst.radius_br);
    push_f32_le(out, inst.radius_bl);
    // offset 32: color (16B, premultiplied)
    push_f32_le(out, inst.color_r);
    push_f32_le(out, inst.color_g);
    push_f32_le(out, inst.color_b);
    push_f32_le(out, inst.color_a);
    // offset 48: stroke_width (4B) + flags (4B) + pad (8B)
    push_f32_le(out, inst.stroke_width);
    push_u32_le(out, inst.flags);
    push_u32_le(out, inst._pad0);
    push_u32_le(out, inst._pad1);
}

pub fn pack_glyph_instance_bytes(inst: GpuGlyphInstanceV1, out: Vec<u8>~) {
    let _ = out.reserve(64);
    // offset 0: dst_rect (16B)
    push_f32_le(out, inst.dst_x);
    push_f32_le(out, inst.dst_y);
    push_f32_le(out, inst.dst_w);
    push_f32_le(out, inst.dst_h);
    // offset 16: uv_rect (16B)
    push_f32_le(out, inst.uv_x0);
    push_f32_le(out, inst.uv_y0);
    push_f32_le(out, inst.uv_x1);
    push_f32_le(out, inst.uv_y1);
    // offset 32: color (16B, premultiplied)
    push_f32_le(out, inst.color_r);
    push_f32_le(out, inst.color_g);
    push_f32_le(out, inst.color_b);
    push_f32_le(out, inst.color_a);
    // offset 48: atlas_page (4B) + offset 52: flags (4B) + offset 56..64: pad (8B)
    push_u32_le(out, inst.atlas_page);
    push_u32_le(out, inst.flags);
    push_u32_le(out, inst._pad0);
    push_u32_le(out, inst._pad1);
}

// Verifies that the packed CPU serializer layout for `layout` matches `candidate` manifest
// (entry, 64B stride, 16B align, field binding slots, locations, semantic names, types, offsets, sizes).
pub fn verify_packed_layout_against_manifest(
    layout: VertexLayoutKind,
    candidate: ShaderManifest^
) -> ()!ManifestMismatch {
    let expected = layout match {
        VertexLayoutKind.RectInstanceV1 => { manifest_rect_sdf() }
        VertexLayoutKind.GlyphInstanceV1 => { manifest_glyph_quad() }
        VertexLayoutKind.ImageInstanceV1 => { manifest_image_quad() }
        VertexLayoutKind.CompositeQuadV1 => { manifest_composite_group() }
    };
    return verify_manifest_compatibility(expected^, candidate);
}

// ============================================================================
// Part 6: Single-Authority GPU Batching, Clipping & Ordering (`PreparedGpuBatches`)
//   ALL GPU backends (Vulkan, WebGPU, D3D12, Metal) consume `PreparedGpuBatches`
//   produced here instead of independently re-traversing `zui_2d.DrawList`!
//   Enforces fail-closed capacity validation for BOTH rects and glyphs BEFORE any
//   backend upload slot or ticket resource is occupied.
// ============================================================================

pub enum GpuPrepareStatus {
    Ready,
    CapacityExceeded,
    NeedsUpload,
    StagingBusy,
    DuplicateActiveTicket,
    NoFreeSlot,
    InvalidState,
    RendererClosing,
}

pub fn gpu_prepare_status_tag(s: GpuPrepareStatus) -> u32 {
    s match {
        GpuPrepareStatus.Ready => { return 1u32; }
        GpuPrepareStatus.CapacityExceeded => { return 2u32; }
        GpuPrepareStatus.NeedsUpload => { return 3u32; }
        GpuPrepareStatus.StagingBusy => { return 4u32; }
        GpuPrepareStatus.DuplicateActiveTicket => { return 5u32; }
        GpuPrepareStatus.NoFreeSlot => { return 6u32; }
        GpuPrepareStatus.InvalidState => { return 7u32; }
        GpuPrepareStatus.RendererClosing => { return 8u32; }
    };
}

pub fn gpu_prepare_status_eq(a: GpuPrepareStatus, b: GpuPrepareStatus) -> bool {
    return gpu_prepare_status_tag(a) == gpu_prepare_status_tag(b);
}

pub enum GpuBatchShaderKind {
    RectSdf,
    GlyphQuad,
}

pub fn gpu_batch_shader_kind_eq(a: GpuBatchShaderKind, b: GpuBatchShaderKind) -> bool {
    let ta = a match {
        GpuBatchShaderKind.RectSdf => { 1u32 }
        GpuBatchShaderKind.GlyphQuad => { 2u32 }
    };
    let tb = b match {
        GpuBatchShaderKind.RectSdf => { 1u32 }
        GpuBatchShaderKind.GlyphQuad => { 2u32 }
    };
    return ta == tb;
}

pub struct GpuBatchSlice {
    pub shader: GpuBatchShaderKind,
    pub clip_px: zui_abi.RectI,
    pub first_instance: u32,
    pub instance_count: u32,
}

pub struct GpuGlyphRequest {
    pub font: zui_abi.FontFaceId,
    pub glyph_id: u32,
    pub codepoint: u32,
    pub baseline_x_px: f64,
    pub baseline_y_px: f64,
    pub font_size_px: f64,
    pub pixel_size_q4: u32,
    pub color: zui_abi.LinearRgba,
}

pub struct PreparedGpuBatches {
    pub status: GpuPrepareStatus,
    pub valid: bool,
    pub viewport_w: f64,
    pub viewport_h: f64,
    pub scale: f64,
    pub max_rect_instances: u64,
    pub max_glyph_instances: u64,
    pub required_rect_instances: u64,
    pub required_glyph_instances: u64,
    pub rect_instances: Vec<GpuRectInstanceV1>,
    pub glyph_requests: Vec<GpuGlyphRequest>,
    pub batches: Vec<GpuBatchSlice>,
    pub culled_ops: i64,
    pub total_draw_ops: i64,
}

fn append_or_merge_gpu_batch_slice(
    batches: Vec<GpuBatchSlice>~,
    barrier_since_last: bool,
    shader: GpuBatchShaderKind,
    clip_px: zui_abi.RectI,
    first_instance: u32,
    count: u32
) {
    if !barrier_since_last && batches.len() > 0 {
        let last_idx = batches.len() - 1;
        let bs = batches.as_mut_slice();
        if gpu_batch_shader_kind_eq(bs[last_idx].shader, shader)
            && rect_i_eq(bs[last_idx].clip_px, clip_px)
            && bs[last_idx].first_instance + bs[last_idx].instance_count == first_instance
        {
            bs[last_idx].instance_count += count;
            return;
        }
    }
    batches.push(GpuBatchSlice {
        shader: shader,
        clip_px: clip_px,
        first_instance: first_instance,
        instance_count: count,
    });
}

// Single authoritative `DrawList` -> ordered GPU batch slices + clipped instances/glyph requests.
// Enforces painter's order, scissor clipping, transform stack, isolation barriers, and strict
// fail-closed capacity bounds for BOTH rects and glyphs (never silently truncates!).
pub fn prepare_gpu_batches_from_draw_list(
    list: zui_2d.DrawList^,
    viewport_w: f64,
    viewport_h: f64,
    scale: f64,
    max_rect_instances: u64,
    max_glyph_instances: u64
) -> PreparedGpuBatches {
    if viewport_w <= 0.0 || viewport_h <= 0.0 {
        return PreparedGpuBatches {
            status: GpuPrepareStatus.InvalidState,
            valid: false,
            viewport_w: viewport_w,
            viewport_h: viewport_h,
            scale: scale,
            max_rect_instances: max_rect_instances,
            max_glyph_instances: max_glyph_instances,
            required_rect_instances: 0u64,
            required_glyph_instances: 0u64,
            rect_instances: Vec.new(),
            glyph_requests: Vec.new(),
            batches: Vec.new(),
            culled_ops: 0,
            total_draw_ops: 0,
        };
    }

    let eff_scale = if scale > 0.0 { scale } else { 1.0 };
    let vp_world = zui_abi.RectF.new(0.0, 0.0, viewport_w, viewport_h);
    let vp_px = zui_abi.snap_rect_physical(vp_world, eff_scale);

    var clip_world_stack: Vec<zui_abi.RectF> = Vec.new();
    clip_world_stack.push(vp_world);
    var clip_px_stack: Vec<zui_abi.RectI> = Vec.new();
    clip_px_stack.push(vp_px);
    var tx_stack: Vec<zui_abi.Transform2D> = Vec.new();
    tx_stack.push(zui_abi.Transform2D.identity());

    var rect_instances: Vec<GpuRectInstanceV1> = Vec.new();
    var glyph_requests: Vec<GpuGlyphRequest> = Vec.new();
    var batches: Vec<GpuBatchSlice> = Vec.new();

    var required_rects: u64 = 0u64;
    var required_glyphs: u64 = 0u64;
    var rect_count: u32 = 0u32;
    var glyph_count: u32 = 0u32;
    var culled_ops: i64 = 0;
    var total_draw_ops: i64 = 0;
    var barrier_since_last = false;
    var overflow = false;

    let ops = list.ops.as_slice();
    let glyphs = list.glyphs.as_slice();
    var i: i64 = 0;
    while i < ops.len() {
        let active_clip_world = clip_world_stack.as_slice()[clip_world_stack.len() - 1];
        let active_clip_px = clip_px_stack.as_slice()[clip_px_stack.len() - 1];
        let active_tx = tx_stack.as_slice()[tx_stack.len() - 1];
        let op = ops[i];

        op match {
            zui_2d.DrawOp.FillRect(fop) => {
                total_draw_ops += 1;
                let wb = active_tx.apply_rect_bounds(fop.rect);
                if wb.intersect(active_clip_world).is_empty() || active_clip_px.is_empty() {
                    culled_ops += 1;
                } else {
                    required_rects += 1u64;
                    if required_rects > max_rect_instances {
                        overflow = true;
                    } else if !overflow {
                        let px_r = zui_abi.RectF.new(
                            wb.x * eff_scale, wb.y * eff_scale, wb.w * eff_scale, wb.h * eff_scale
                        );
                        let px_rad = zui_abi.CornerRadiiF {
                            tl: fop.radii.tl * eff_scale,
                            tr: fop.radii.tr * eff_scale,
                            br: fop.radii.br * eff_scale,
                            bl: fop.radii.bl * eff_scale,
                        };
                        let inst = GpuRectInstanceV1.from_rect(px_r, px_rad, fop.color, 0.0f32, 0u32);
                        rect_instances.push(inst);
                        append_or_merge_gpu_batch_slice(
                            batches~, barrier_since_last, GpuBatchShaderKind.RectSdf, active_clip_px, rect_count, 1u32
                        );
                        rect_count += 1u32;
                        barrier_since_last = false;
                    }
                }
            }
            zui_2d.DrawOp.StrokeRect(sop) => {
                total_draw_ops += 1;
                let wb = active_tx.apply_rect_bounds(sop.rect);
                if wb.intersect(active_clip_world).is_empty() || active_clip_px.is_empty() {
                    culled_ops += 1;
                } else {
                    required_rects += 1u64;
                    if required_rects > max_rect_instances {
                        overflow = true;
                    } else if !overflow {
                        let px_r = zui_abi.RectF.new(
                            wb.x * eff_scale, wb.y * eff_scale, wb.w * eff_scale, wb.h * eff_scale
                        );
                        let px_rad = zui_abi.CornerRadiiF {
                            tl: sop.radii.tl * eff_scale,
                            tr: sop.radii.tr * eff_scale,
                            br: sop.radii.br * eff_scale,
                            bl: sop.radii.bl * eff_scale,
                        };
                        let sw = f32(zui_abi.f64_max(1.0, sop.width * eff_scale));
                        let inst = GpuRectInstanceV1.from_rect(px_r, px_rad, sop.color, sw, 1u32);
                        rect_instances.push(inst);
                        append_or_merge_gpu_batch_slice(
                            batches~, barrier_since_last, GpuBatchShaderKind.RectSdf, active_clip_px, rect_count, 1u32
                        );
                        rect_count += 1u32;
                        barrier_since_last = false;
                    }
                }
            }
            zui_2d.DrawOp.GlyphRun(gop) => {
                total_draw_ops += 1;
                let start = zui_abi.i64_max(0, gop.glyph_start);
                let end = zui_abi.i64_min(glyphs.len(), gop.glyph_start + gop.glyph_count);
                let wb = glyph_run_world_bounds(list, gop, active_tx);
                if start >= end || active_clip_px.is_empty() || wb.intersect(active_clip_world).is_empty() {
                    culled_ops += 1;
                } else {
                    let batch_first = glyph_count;
                    var added: u32 = 0u32;
                    var gi = start;
                    while gi < end {
                        let pg = glyphs[gi];
                        // Skip pure whitespace scalars
                        if pg.codepoint != 32u32 && pg.codepoint != 9u32 && pg.codepoint != 10u32 && pg.codepoint != 13u32 {
                            required_glyphs += 1u64;
                            if required_glyphs > max_glyph_instances {
                                overflow = true;
                            } else if !overflow {
                                let base_pt = active_tx.apply_point(zui_abi.PointF.new(
                                    gop.origin.x + pg.x, gop.origin.y + pg.y
                                ));
                                let eff_font_px = zui_abi.effective_glyph_pixel_size(pg.font_size_px, eff_scale, active_tx);
                                let eff_px_q4 = zui_abi.quantize_glyph_pixel_size_q4(eff_font_px);
                                glyph_requests.push(GpuGlyphRequest {
                                    font: pg.font,
                                    glyph_id: pg.glyph_id,
                                    codepoint: pg.codepoint,
                                    baseline_x_px: base_pt.x * eff_scale,
                                    baseline_y_px: base_pt.y * eff_scale,
                                    font_size_px: eff_font_px,
                                    pixel_size_q4: eff_px_q4,
                                    color: gop.color,
                                });
                                glyph_count += 1u32;
                                added += 1u32;
                            }
                        }
                        gi += 1;
                    }
                    if !overflow && added > 0u32 {
                        append_or_merge_gpu_batch_slice(
                            batches~, barrier_since_last, GpuBatchShaderKind.GlyphQuad, active_clip_px, batch_first, added
                        );
                        barrier_since_last = false;
                    }
                }
            }
            zui_2d.DrawOp.PushClip(cop) => {
                let wc = active_tx.apply_rect_bounds(cop.rect);
                let next_w = active_clip_world.intersect(wc);
                let next_px = active_clip_px.intersect(zui_abi.snap_rect_physical(wc, eff_scale));
                clip_world_stack.push(next_w);
                clip_px_stack.push(next_px);
            }
            zui_2d.DrawOp.PopClip() => {
                if clip_world_stack.len() > 1 {
                    let _ = clip_world_stack.pop();
                    let _ = clip_px_stack.pop();
                }
            }
            zui_2d.DrawOp.PushTransform(t) => {
                tx_stack.push(active_tx.mul(t));
            }
            zui_2d.DrawOp.PopTransform() => {
                if tx_stack.len() > 1 {
                    let _ = tx_stack.pop();
                }
            }
            zui_2d.DrawOp.PushOpacityGroup(_) => {
                barrier_since_last = true;
            }
            zui_2d.DrawOp.PopOpacityGroup() => {
                barrier_since_last = true;
            }
            _ => {}
        };
        i += 1;
    }

    if overflow || required_rects > max_rect_instances || required_glyphs > max_glyph_instances {
        return PreparedGpuBatches {
            status: GpuPrepareStatus.CapacityExceeded,
            valid: false,
            viewport_w: viewport_w,
            viewport_h: viewport_h,
            scale: eff_scale,
            max_rect_instances: max_rect_instances,
            max_glyph_instances: max_glyph_instances,
            required_rect_instances: required_rects,
            required_glyph_instances: required_glyphs,
            rect_instances: Vec.new(),
            glyph_requests: Vec.new(),
            batches: Vec.new(),
            culled_ops: culled_ops,
            total_draw_ops: total_draw_ops,
        };
    }

    return PreparedGpuBatches {
        status: GpuPrepareStatus.Ready,
        valid: true,
        viewport_w: viewport_w,
        viewport_h: viewport_h,
        scale: eff_scale,
        max_rect_instances: max_rect_instances,
        max_glyph_instances: max_glyph_instances,
        required_rect_instances: required_rects,
        required_glyph_instances: required_glyphs,
        rect_instances: rect_instances,
        glyph_requests: glyph_requests,
        batches: batches,
        culled_ops: culled_ops,
        total_draw_ops: total_draw_ops,
    };
}

// ============================================================================
// Part 6: Cross-Platform 3D World-Space UI Panel Math & Raycast Occlusion
//   Engine-agnostic right-handed 3D math targeting Vulkan clip space
//   (x in [-1, 1], y in [-1, 1] top-down, z in [0, 1] near-to-far) and
//   top-left UI texture coordinates (u in [0, 1] left-to-right, v in [0, 1] top-to-bottom).
// ============================================================================

pub struct Vec3 {
    pub x: f64,
    pub y: f64,
    pub z: f64,
}

impl Vec3 {
    pub fn zero() -> Vec3 {
        return Vec3 { x: 0.0, y: 0.0, z: 0.0 };
    }

    pub fn new(x: f64, y: f64, z: f64) -> Vec3 {
        return Vec3 { x: x, y: y, z: z };
    }

    pub fn add(self^, rhs: Vec3) -> Vec3 {
        return Vec3 { x: self.x + rhs.x, y: self.y + rhs.y, z: self.z + rhs.z };
    }

    pub fn sub(self^, rhs: Vec3) -> Vec3 {
        return Vec3 { x: self.x - rhs.x, y: self.y - rhs.y, z: self.z - rhs.z };
    }

    pub fn scale(self^, s: f64) -> Vec3 {
        return Vec3 { x: self.x * s, y: self.y * s, z: self.z * s };
    }

    pub fn dot(self^, rhs: Vec3) -> f64 {
        return self.x * rhs.x + self.y * rhs.y + self.z * rhs.z;
    }

    pub fn cross(self^, rhs: Vec3) -> Vec3 {
        return Vec3 {
            x: self.y * rhs.z - self.z * rhs.y,
            y: self.z * rhs.x - self.x * rhs.z,
            z: self.x * rhs.y - self.y * rhs.x,
        };
    }

    pub fn length_sq(self^) -> f64 {
        return self.x * self.x + self.y * self.y + self.z * self.z;
    }

    pub fn length(self^) -> f64 {
        return zui_abi.f64_sqrt(self.length_sq());
    }

    pub fn normalize(self^) -> Vec3 {
        let len = self.length();
        if len <= 1.0e-12 {
            return Vec3.zero();
        }
        let inv = 1.0 / len;
        return Vec3 { x: self.x * inv, y: self.y * inv, z: self.z * inv };
    }
}

pub struct Vec4 {
    pub x: f64,
    pub y: f64,
    pub z: f64,
    pub w: f64,
}

impl Vec4 {
    pub fn new(x: f64, y: f64, z: f64, w: f64) -> Vec4 {
        return Vec4 { x: x, y: y, z: z, w: w };
    }
}

// Column-major 4x4 matrix: element (row, col) is stored at `m[col * 4 + row]`.
// Directly matches GLSL `mat4` column-major memory layout.
pub struct Mat4 {
    pub m: [f64; 16],
}

impl Mat4 {
    pub fn identity() -> Mat4 {
        return Mat4 {
            m: [
                1.0, 0.0, 0.0, 0.0,
                0.0, 1.0, 0.0, 0.0,
                0.0, 0.0, 1.0, 0.0,
                0.0, 0.0, 0.0, 1.0,
            ],
        };
    }

    pub fn mul(self^, rhs: Mat4) -> Mat4 {
        var out: [f64; 16] = [0.0; 16];
        var col: i64 = 0;
        while col < 4 {
            var row: i64 = 0;
            while row < 4 {
                out[col * 4 + row] =
                    self.m[0 * 4 + row] * rhs.m[col * 4 + 0]
                    + self.m[1 * 4 + row] * rhs.m[col * 4 + 1]
                    + self.m[2 * 4 + row] * rhs.m[col * 4 + 2]
                    + self.m[3 * 4 + row] * rhs.m[col * 4 + 3];
                row += 1;
            }
            col += 1;
        }
        return Mat4 { m: out };
    }

    pub fn mul_vec4(self^, v: Vec4) -> Vec4 {
        return Vec4 {
            x: self.m[0] * v.x + self.m[4] * v.y + self.m[8] * v.z + self.m[12] * v.w,
            y: self.m[1] * v.x + self.m[5] * v.y + self.m[9] * v.z + self.m[13] * v.w,
            z: self.m[2] * v.x + self.m[6] * v.y + self.m[10] * v.z + self.m[14] * v.w,
            w: self.m[3] * v.x + self.m[7] * v.y + self.m[11] * v.z + self.m[15] * v.w,
        };
    }

    // Right-handed Vulkan perspective projection:
    //   - Y-down clip space (`y_ndc = -1` top, `+1` bottom)
    //   - Depth `z_ndc in [0, 1]` (`near_z -> 0.0`, `far_z -> 1.0`, compatible with `VK_COMPARE_OP_LESS`)
    pub fn perspective_vk(fov_y_rad: f64, aspect: f64, near_z: f64, far_z: f64) -> Mat4 {
        let half_fov = fov_y_rad * 0.5;
        let s = zui_abi.f64_sin(half_fov);
        let c = zui_abi.f64_cos(half_fov);
        if zui_abi.f64_abs(s) <= 1.0e-12 || aspect <= 1.0e-12 || far_z <= near_z {
            return Mat4.identity();
        }
        let f = c / s; // 1 / tan(fov_y / 2)
        let dz = far_z - near_z;
        return Mat4 {
            m: [
                f / aspect, 0.0, 0.0, 0.0,
                0.0, -f, 0.0, 0.0,
                0.0, 0.0, -far_z / dz, -1.0,
                0.0, 0.0, -(far_z * near_z) / dz, 0.0,
            ],
        };
    }

    // Right-handed look-at view matrix (camera looks down `-Z` in camera space).
    pub fn look_at(eye: Vec3, target: Vec3, world_up: Vec3) -> Mat4 {
        let fwd = target.sub(eye).normalize();
        let r = fwd.cross(world_up).normalize();
        let u = r.cross(fwd);
        return Mat4 {
            m: [
                r.x, u.x, -fwd.x, 0.0,
                r.y, u.y, -fwd.y, 0.0,
                r.z, u.z, -fwd.z, 0.0,
                -r.dot(eye), -u.dot(eye), fwd.dot(eye), 1.0,
            ],
        };
    }

    // Exact 4x4 cofactor/adjugate inversion in f64. Returns `None` if singular.
    pub fn invert(self^) -> Option<Mat4> {
        let m = self.m;
        var inv: [f64; 16] = [0.0; 16];

        inv[0] = m[5] * m[10] * m[15] - m[5] * m[11] * m[14] - m[9] * m[6] * m[15]
               + m[9] * m[7] * m[14] + m[13] * m[6] * m[11] - m[13] * m[7] * m[10];
        inv[4] = -m[4] * m[10] * m[15] + m[4] * m[11] * m[14] + m[8] * m[6] * m[15]
               - m[8] * m[7] * m[14] - m[12] * m[6] * m[11] + m[12] * m[7] * m[10];
        inv[8] = m[4] * m[9] * m[15] - m[4] * m[11] * m[13] - m[8] * m[5] * m[15]
               + m[8] * m[7] * m[13] + m[12] * m[5] * m[11] - m[12] * m[7] * m[9];
        inv[12] = -m[4] * m[9] * m[14] + m[4] * m[10] * m[13] + m[8] * m[5] * m[14]
                - m[8] * m[6] * m[13] - m[12] * m[5] * m[10] + m[12] * m[6] * m[9];

        inv[1] = -m[1] * m[10] * m[15] + m[1] * m[11] * m[14] + m[9] * m[2] * m[15]
               - m[9] * m[3] * m[14] - m[13] * m[2] * m[11] + m[13] * m[3] * m[10];
        inv[5] = m[0] * m[10] * m[15] - m[0] * m[11] * m[14] - m[8] * m[2] * m[15]
               + m[8] * m[3] * m[14] + m[12] * m[2] * m[11] - m[12] * m[3] * m[10];
        inv[9] = -m[0] * m[9] * m[15] + m[0] * m[11] * m[13] + m[8] * m[1] * m[15]
               - m[8] * m[3] * m[13] - m[12] * m[1] * m[11] + m[12] * m[3] * m[9];
        inv[13] = m[0] * m[9] * m[14] - m[0] * m[10] * m[13] - m[8] * m[1] * m[14]
                + m[8] * m[2] * m[13] + m[12] * m[1] * m[10] - m[12] * m[2] * m[9];

        inv[2] = m[1] * m[6] * m[15] - m[1] * m[7] * m[14] - m[5] * m[2] * m[15]
               + m[5] * m[3] * m[14] + m[13] * m[2] * m[7] - m[13] * m[3] * m[6];
        inv[6] = -m[0] * m[6] * m[15] + m[0] * m[7] * m[14] + m[4] * m[2] * m[15]
               - m[4] * m[3] * m[14] - m[12] * m[2] * m[7] + m[12] * m[3] * m[6];
        inv[10] = m[0] * m[5] * m[15] - m[0] * m[7] * m[13] - m[4] * m[1] * m[15]
                + m[4] * m[3] * m[13] + m[12] * m[1] * m[7] - m[12] * m[3] * m[5];
        inv[14] = -m[0] * m[5] * m[14] + m[0] * m[6] * m[13] + m[4] * m[1] * m[14]
                - m[4] * m[2] * m[13] - m[12] * m[1] * m[6] + m[12] * m[2] * m[5];

        inv[3] = -m[1] * m[6] * m[11] + m[1] * m[7] * m[10] + m[5] * m[2] * m[11]
               - m[5] * m[3] * m[10] - m[9] * m[2] * m[7] + m[9] * m[3] * m[6];
        inv[7] = m[0] * m[6] * m[11] - m[0] * m[7] * m[10] - m[4] * m[2] * m[11]
               + m[4] * m[3] * m[10] + m[8] * m[2] * m[7] - m[8] * m[3] * m[6];
        inv[11] = -m[0] * m[5] * m[11] + m[0] * m[7] * m[9] + m[4] * m[1] * m[11]
                - m[4] * m[3] * m[9] - m[8] * m[1] * m[7] + m[8] * m[3] * m[5];
        inv[15] = m[0] * m[5] * m[10] - m[0] * m[6] * m[9] - m[4] * m[1] * m[10]
                + m[4] * m[2] * m[9] + m[8] * m[1] * m[6] - m[8] * m[2] * m[5];

        let det = m[0] * inv[0] + m[1] * inv[4] + m[2] * inv[8] + m[3] * inv[12];
        if zui_abi.f64_abs(det) <= 1.0e-12 {
            return Option.<Mat4>.None();
        }
        let inv_det = 1.0 / det;
        var i: i64 = 0;
        while i < 16 {
            inv[i] = inv[i] * inv_det;
            i += 1;
        }
        return Option.<Mat4>.Some(Mat4 { m: inv });
    }

    pub fn to_f32_array(self^) -> [f32; 16] {
        var out: [f32; 16] = [0.0f32; 16];
        var i: i64 = 0;
        while i < 16 {
            out[i] = f32(self.m[i]);
            i += 1;
        }
        return out;
    }
}

pub struct Ray3 {
    pub origin: Vec3,
    pub dir: Vec3,
}

impl Ray3 {
    pub fn new(origin: Vec3, dir: Vec3) -> Ray3 {
        return Ray3 { origin: origin, dir: dir.normalize() };
    }

    pub fn at(self^, t: f64) -> Vec3 {
        return self.origin.add(self.dir.scale(t));
    }
}

pub struct Aabb3 {
    pub min: Vec3,
    pub max: Vec3,
}

impl Aabb3 {
    pub fn new(min: Vec3, max: Vec3) -> Aabb3 {
        return Aabb3 {
            min: Vec3.new(
                zui_abi.f64_min(min.x, max.x),
                zui_abi.f64_min(min.y, max.y),
                zui_abi.f64_min(min.z, max.z)
            ),
            max: Vec3.new(
                zui_abi.f64_max(min.x, max.x),
                zui_abi.f64_max(min.y, max.y),
                zui_abi.f64_max(min.z, max.z)
            ),
        };
    }
}

pub struct WorldPanel3D {
    pub center: Vec3,
    pub right: Vec3,
    pub up: Vec3,
    pub normal: Vec3,
    pub world_width: f64,
    pub world_height: f64,
    pub logical_width: f64,
    pub logical_height: f64,
    pub double_sided: bool,
}

impl WorldPanel3D {
    pub fn new(
        center: Vec3,
        right: Vec3,
        up: Vec3,
        normal: Vec3,
        world_width: f64,
        world_height: f64,
        logical_width: f64,
        logical_height: f64,
        double_sided: bool
    ) -> WorldPanel3D {
        return WorldPanel3D {
            center: center,
            right: right.normalize(),
            up: up.normalize(),
            normal: normal.normalize(),
            world_width: world_width,
            world_height: world_height,
            logical_width: logical_width,
            logical_height: logical_height,
            double_sided: double_sided,
        };
    }

    // Convenience builder for an upright world-space panel rotated around +Y by `yaw_rad`.
    // At `yaw_rad == 0`, panel faces +Z (`right=(1,0,0), up=(0,1,0), normal=(0,0,1)`).
    pub fn from_yaw(
        center: Vec3,
        yaw_rad: f64,
        world_width: f64,
        world_height: f64,
        logical_width: f64,
        logical_height: f64,
        double_sided: bool
    ) -> WorldPanel3D {
        let c = zui_abi.f64_cos(yaw_rad);
        let s = zui_abi.f64_sin(yaw_rad);
        let right = Vec3.new(c, 0.0, -s).normalize();
        let up = Vec3.new(0.0, 1.0, 0.0);
        let normal = Vec3.new(s, 0.0, c).normalize();
        return WorldPanel3D {
            center: center,
            right: right,
            up: up,
            normal: normal,
            world_width: world_width,
            world_height: world_height,
            logical_width: logical_width,
            logical_height: logical_height,
            double_sided: double_sided,
        };
    }

    // Maps panel texture UV `(u, v)` (`u=0..1` left-to-right, `v=0..1` top-to-bottom)
    // to the exact 3D world-space point on the panel surface.
    pub fn uv_to_world(self^, u: f64, v: f64) -> Vec3 {
        let local_x = (u - 0.5) * self.world_width;
        let local_y = (0.5 - v) * self.world_height;
        return self.center.add(self.right.scale(local_x)).add(self.up.scale(local_y));
    }

    // Maps logical UI coordinates `(lx, ly)` in `[0, logical_width] x [0, logical_height]`
    // to the exact 3D world-space point on the panel surface.
    pub fn logical_to_world(self^, lx: f64, ly: f64) -> Vec3 {
        let u = if self.logical_width > 1.0e-12 { lx / self.logical_width } else { 0.5 };
        let v = if self.logical_height > 1.0e-12 { ly / self.logical_height } else { 0.5 };
        return self.uv_to_world(u, v);
    }
}

pub struct ScreenProjectResult {
    pub visible: bool,
    pub px: f64,
    pub py: f64,
    pub ndc_z: f64,
}

pub struct AabbHitResult {
    pub hit: bool,
    pub t: f64,
}

pub struct WorldPickResult {
    pub hit_panel: bool,
    pub occluded: bool,
    pub panel_t: f64,
    pub occluder_t: f64,
    pub uv_x: f64,
    pub uv_y: f64,
    pub logical_x: f64,
    pub logical_y: f64,
}

impl WorldPickResult {
    pub fn miss() -> WorldPickResult {
        return WorldPickResult {
            hit_panel: false,
            occluded: false,
            panel_t: 0.0,
            occluder_t: 0.0,
            uv_x: 0.0,
            uv_y: 0.0,
            logical_x: 0.0,
            logical_y: 0.0,
        };
    }
}

// Projects a 3D world point through a Vulkan `view_proj` matrix into screen pixel coordinates
// `(px, py)` in `[0, vp_w] x [0, vp_h]` (`py = 0` at top, `py = vp_h` at bottom).
pub fn project_world_point_to_screen(
    p: Vec3,
    view_proj: Mat4,
    vp_w: f64,
    vp_h: f64
) -> ScreenProjectResult {
    let clip = view_proj.mul_vec4(Vec4.new(p.x, p.y, p.z, 1.0));
    if clip.w <= 1.0e-9 {
        return ScreenProjectResult { visible: false, px: 0.0, py: 0.0, ndc_z: -1.0 };
    }
    let inv_w = 1.0 / clip.w;
    let ndc_x = clip.x * inv_w;
    let ndc_y = clip.y * inv_w;
    let ndc_z = clip.z * inv_w;
    let px = (ndc_x * 0.5 + 0.5) * vp_w;
    let py = (ndc_y * 0.5 + 0.5) * vp_h;
    let visible = ndc_z >= 0.0 && ndc_z <= 1.0
        && ndc_x >= -1.0 && ndc_x <= 1.0
        && ndc_y >= -1.0 && ndc_y <= 1.0;
    return ScreenProjectResult { visible: visible, px: px, py: py, ndc_z: ndc_z };
}

// Unprojects a Vulkan screen pixel `(px, py)` (top-left origin) into a world-space ray
// starting on the near clip plane (`z_ndc = 0.0`) and pointing toward the far clip plane (`z_ndc = 1.0`).
pub fn screen_pixel_to_world_ray(
    px: f64,
    py: f64,
    vp_w: f64,
    vp_h: f64,
    inv_view_proj: Mat4
) -> Ray3 {
    if vp_w <= 1.0e-12 || vp_h <= 1.0e-12 {
        return Ray3 { origin: Vec3.zero(), dir: Vec3.new(0.0, 0.0, -1.0) };
    }
    let ndc_x = (px / vp_w) * 2.0 - 1.0;
    let ndc_y = (py / vp_h) * 2.0 - 1.0;

    let near_h = inv_view_proj.mul_vec4(Vec4.new(ndc_x, ndc_y, 0.0, 1.0));
    let far_h = inv_view_proj.mul_vec4(Vec4.new(ndc_x, ndc_y, 1.0, 1.0));
    if zui_abi.f64_abs(near_h.w) <= 1.0e-12 || zui_abi.f64_abs(far_h.w) <= 1.0e-12 {
        return Ray3 { origin: Vec3.zero(), dir: Vec3.new(0.0, 0.0, -1.0) };
    }
    let p_near = Vec3.new(near_h.x / near_h.w, near_h.y / near_h.w, near_h.z / near_h.w);
    let p_far = Vec3.new(far_h.x / far_h.w, far_h.y / far_h.w, far_h.z / far_h.w);
    return Ray3.new(p_near, p_far.sub(p_near));
}

// Intersects a world-space ray against a bounded 3D UI panel quad.
// Enforces front-face culling unless `panel.double_sided == true` and maps UV `(u, v) in [0, 1]^2`
// to top-left logical UI coordinates `(logical_x, logical_y)`.
pub fn ray_intersect_world_panel(ray: Ray3, panel: WorldPanel3D) -> WorldPickResult {
    if panel.world_width <= 1.0e-12 || panel.world_height <= 1.0e-12 {
        return WorldPickResult.miss();
    }
    let denom = ray.dir.dot(panel.normal);
    if !panel.double_sided {
        // Front-face hit requires ray travelling opposite to panel outward normal.
        if denom >= -1.0e-9 {
            return WorldPickResult.miss();
        }
    } else {
        if zui_abi.f64_abs(denom) <= 1.0e-9 {
            return WorldPickResult.miss();
        }
    }

    let t = panel.center.sub(ray.origin).dot(panel.normal) / denom;
    if t <= 1.0e-9 {
        return WorldPickResult.miss();
    }

    let hit_pt = ray.at(t);
    let rel = hit_pt.sub(panel.center);
    let local_x = rel.dot(panel.right);
    let local_y = rel.dot(panel.up);
    let u = local_x / panel.world_width + 0.5;
    let v = 0.5 - local_y / panel.world_height;

    if u < 0.0 || u > 1.0 || v < 0.0 || v > 1.0 {
        return WorldPickResult.miss();
    }

    return WorldPickResult {
        hit_panel: true,
        occluded: false,
        panel_t: t,
        occluder_t: 0.0,
        uv_x: u,
        uv_y: v,
        logical_x: u * panel.logical_width,
        logical_y: v * panel.logical_height,
    };
}

// Slab-method ray-AABB intersection returning the nearest positive hit distance `t > 0`.
pub fn ray_intersect_aabb(ray: Ray3, box3: Aabb3) -> AabbHitResult {
    var tmin: f64 = -1.0e30;
    var tmax: f64 = 1.0e30;

    // X slab
    if zui_abi.f64_abs(ray.dir.x) < 1.0e-12 {
        if ray.origin.x < box3.min.x || ray.origin.x > box3.max.x {
            return AabbHitResult { hit: false, t: 0.0 };
        }
    } else {
        let inv_x = 1.0 / ray.dir.x;
        var tx0 = (box3.min.x - ray.origin.x) * inv_x;
        var tx1 = (box3.max.x - ray.origin.x) * inv_x;
        if tx0 > tx1 { let tmp = tx0; tx0 = tx1; tx1 = tmp; }
        tmin = zui_abi.f64_max(tmin, tx0);
        tmax = zui_abi.f64_min(tmax, tx1);
        if tmax < tmin { return AabbHitResult { hit: false, t: 0.0 }; }
    }

    // Y slab
    if zui_abi.f64_abs(ray.dir.y) < 1.0e-12 {
        if ray.origin.y < box3.min.y || ray.origin.y > box3.max.y {
            return AabbHitResult { hit: false, t: 0.0 };
        }
    } else {
        let inv_y = 1.0 / ray.dir.y;
        var ty0 = (box3.min.y - ray.origin.y) * inv_y;
        var ty1 = (box3.max.y - ray.origin.y) * inv_y;
        if ty0 > ty1 { let tmp = ty0; ty0 = ty1; ty1 = tmp; }
        tmin = zui_abi.f64_max(tmin, ty0);
        tmax = zui_abi.f64_min(tmax, ty1);
        if tmax < tmin { return AabbHitResult { hit: false, t: 0.0 }; }
    }

    // Z slab
    if zui_abi.f64_abs(ray.dir.z) < 1.0e-12 {
        if ray.origin.z < box3.min.z || ray.origin.z > box3.max.z {
            return AabbHitResult { hit: false, t: 0.0 };
        }
    } else {
        let inv_z = 1.0 / ray.dir.z;
        var tz0 = (box3.min.z - ray.origin.z) * inv_z;
        var tz1 = (box3.max.z - ray.origin.z) * inv_z;
        if tz0 > tz1 { let tmp = tz0; tz0 = tz1; tz1 = tmp; }
        tmin = zui_abi.f64_max(tmin, tz0);
        tmax = zui_abi.f64_min(tmax, tz1);
        if tmax < tmin { return AabbHitResult { hit: false, t: 0.0 }; }
    }

    if tmax <= 1.0e-9 {
        return AabbHitResult { hit: false, t: 0.0 };
    }
    let hit_t = if tmin > 1.0e-9 { tmin } else { 1.0e-9 };
    return AabbHitResult { hit: true, t: hit_t };
}

// World-space 3D UI raycast with AABB depth occlusion test:
//   - Returns `hit_panel == true` ONLY if the ray hits the panel AND no occluder has `0 < t_occ < t_panel`.
//   - If an occluder sits strictly in front of the panel (`0 < t_occ < t_panel`), sets
//     `hit_panel = false, occluded = true, occluder_t = nearest_occ, panel_t = t_panel`.
//   - Occluders strictly BEHIND the panel (`t_occ > t_panel`) NEVER block the panel hit!
pub fn pick_world_panel_with_occluders(
    ray: Ray3,
    panel: WorldPanel3D,
    occluders: [Aabb3]^
) -> WorldPickResult {
    let base = ray_intersect_world_panel(ray, panel);
    if !base.hit_panel {
        return WorldPickResult.miss();
    }

    var found_blocking = false;
    var nearest_occ_t: f64 = 1.0e30;
    var i: i64 = 0;
    while i < occluders.len() {
        let oh = ray_intersect_aabb(ray, occluders[i]);
        if oh.hit && oh.t > 0.0 && oh.t < base.panel_t - 1.0e-6 {
            if !found_blocking || oh.t < nearest_occ_t {
                found_blocking = true;
                nearest_occ_t = oh.t;
            }
        }
        i += 1;
    }

    if found_blocking {
        return WorldPickResult {
            hit_panel: false,
            occluded: true,
            panel_t: base.panel_t,
            occluder_t: nearest_occ_t,
            uv_x: base.uv_x,
            uv_y: base.uv_y,
            logical_x: base.logical_x,
            logical_y: base.logical_y,
        };
    }
    return base;
}
