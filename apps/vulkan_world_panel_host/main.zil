// ZUI Workstream W2 Runnable World-Space 3D UI Panel & Raycast Occlusion Host
// (`apps/vulkan_world_panel_host`):
//   Reuses the EXACT SAME `zui_settings_panel.SettingsWorkbench` (zero duplicated UI code!)
//   rendered in Pass 1 into a sampleable `560x420` `VK_FORMAT_R8G8B8A8_SRGB` texture
//   (`finalLayout = SHADER_READ_ONLY_OPTIMAL`) and sampled directly in Pass 2 onto an angled
//   3D world-space panel quad with hardware `VK_FORMAT_D32_SFLOAT` depth testing and a real
//   3D foreground copper occluder pillar.
//
// CLI:
//   --out-dir <dir>       Export Frame 1..5 real GPU readback P6 PPMs into <dir>
//   --shader-dir <path>   Override directory containing compiled *.spv binaries

import std.env as env;
import std.io as io;
import zui_abi;
import zui_2d;
import zui_gfx;
import zui_settings_panel as sp;
import zui_platform_linux as zpl;
import zui_vulkan_backend as zui_vk;
import world_scene_ctx as wctx;

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
}

fn clone_bytes(s: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(s.len());
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
    return out;
}

fn join_out_path(dir: [u8]^, file: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(dir.len() + 1 + file.len());
    var i: i64 = 0;
    while i < dir.len() {
        out.push(dir[i]);
        i += 1;
    }
    if out.len() > 0 && out.as_slice()[out.len() - 1] != 47u8 {
        out.push(47u8);
    }
    i = 0;
    while i < file.len() {
        out.push(file[i]);
        i += 1;
    }
    return out;
}

fn push_bytes(out: Vec<u8>~, s: [u8]^) {
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
}

fn push_u64(out: Vec<u8>~, v: u64) {
    if v == 0u64 {
        out.push(48u8);
        return;
    }
    var digits: Vec<u8> = Vec.new();
    var n = v;
    while n > 0u64 {
        digits.push(u8(48u64 + (n % 10u64)));
        n = n / 10u64;
    }
    var i = digits.len() - 1;
    while i >= 0 {
        out.push(digits.as_slice()[i]);
        i -= 1;
    }
}

fn push_i64(out: Vec<u8>~, v: i64) {
    if v < 0 {
        out.push(45u8);
        push_u64(out, u64(-v));
    } else {
        push_u64(out, u64(v));
    }
}

fn push_rgb(out: Vec<u8>~, px: zui_vk.RgbaPixel) {
    push_bytes(out, "rgb(");
    push_u64(out, u64(px.r));
    push_bytes(out, ",");
    push_u64(out, u64(px.g));
    push_bytes(out, ",");
    push_u64(out, u64(px.b));
    push_bytes(out, ")");
}

fn sample_rgba(buf: [u8]^, w: u32, h: u32, x: u32, y: u32) -> zui_vk.RgbaPixel {
    if x >= w || y >= h {
        return zui_vk.RgbaPixel { r: 0u8, g: 0u8, b: 0u8, a: 0u8 };
    }
    let idx = (i64(y) * i64(w) + i64(x)) * 4;
    if idx + 3 >= buf.len() {
        return zui_vk.RgbaPixel { r: 0u8, g: 0u8, b: 0u8, a: 0u8 };
    }
    return zui_vk.RgbaPixel { r: buf[idx], g: buf[idx + 1], b: buf[idx + 2], a: buf[idx + 3] };
}

fn abs_diff_u8(a: u8, b: u8) -> i64 {
    let d = i64(a) - i64(b);
    return if d < 0 { -d } else { d };
}

fn pixel_near(p: zui_vk.RgbaPixel, r: u8, g: u8, b: u8, tol: i64) -> bool {
    return abs_diff_u8(p.r, r) <= tol
        && abs_diff_u8(p.g, g) <= tol
        && abs_diff_u8(p.b, b) <= tol;
}

fn count_diff_pixels(a: [u8]^, b: [u8]^, w: u32, h: u32, thresh: i64) -> i64 {
    let count = i64(w) * i64(h);
    if a.len() < count * 4 || b.len() < count * 4 { return 0; }
    var diffs: i64 = 0;
    var i: i64 = 0;
    while i < count {
        let at = i * 4;
        let d = abs_diff_u8(a[at], b[at]) + abs_diff_u8(a[at + 1], b[at + 1]) + abs_diff_u8(a[at + 2], b[at + 2]);
        if d > thresh {
            diffs += 1;
        }
        i += 1;
    }
    return diffs;
}

// ============================================================================
// Visible-Frame Picking Snapshot (`VisibleFramePickSnapshot`)
//   Immutable geometry + camera snapshot captured ONLY when a 3D frame finishes
//   rendering and presenting on the GPU. Pointer raycasts MUST pick strictly
//   against this snapshot — NEVER against unrendered pending camera/panel state.
// ============================================================================

pub struct VisibleFramePickSnapshot {
    pub valid: bool,
    pub frame_seq: u64,
    pub scene_width: u32,
    pub scene_height: u32,
    pub camera_eye: zui_gfx.Vec3,
    pub camera_target: zui_gfx.Vec3,
    pub view_proj: zui_gfx.Mat4,
    pub inv_view_proj: zui_gfx.Mat4,
    pub panel: zui_gfx.WorldPanel3D,
    pub occluders: Vec<zui_gfx.Aabb3>,
}

impl VisibleFramePickSnapshot {
    pub fn empty() -> VisibleFramePickSnapshot {
        return VisibleFramePickSnapshot {
            valid: false,
            frame_seq: 0u64,
            scene_width: 0u32,
            scene_height: 0u32,
            camera_eye: zui_gfx.Vec3.zero(),
            camera_target: zui_gfx.Vec3.zero(),
            view_proj: zui_gfx.Mat4.identity(),
            inv_view_proj: zui_gfx.Mat4.identity(),
            panel: zui_gfx.WorldPanel3D.from_yaw(zui_gfx.Vec3.zero(), 0.0, 0.0, 0.0, 0.0, 0.0, false),
            occluders: Vec.new(),
        };
    }

    pub fn project_panel_logical_to_screen(self^, lx: f64, ly: f64) -> zui_gfx.ScreenProjectResult {
        if !self.valid || self.scene_width == 0u32 || self.scene_height == 0u32 {
            return zui_gfx.ScreenProjectResult { visible: false, px: 0.0, py: 0.0, ndc_z: -1.0 };
        }
        let wp = self.panel.logical_to_world(lx, ly);
        return zui_gfx.project_world_point_to_screen(
            wp,
            self.view_proj,
            f64(self.scene_width),
            f64(self.scene_height)
        );
    }

    pub fn pick_screen_pixel(self^, px: f64, py: f64) -> zui_gfx.WorldPickResult {
        if !self.valid || self.scene_width == 0u32 || self.scene_height == 0u32 {
            return zui_gfx.WorldPickResult.miss();
        }
        let ray = zui_gfx.screen_pixel_to_world_ray(
            px,
            py,
            f64(self.scene_width),
            f64(self.scene_height),
            self.inv_view_proj
        );
        return zui_gfx.pick_world_panel_with_occluders(
            ray,
            self.panel,
            self.occluders.as_slice()
        );
    }
}

// ============================================================================
// World-Space 3D UI Session (`WorldPanel3DSession`)
// ============================================================================

pub struct WorldClickOutcome {
    pub pick: zui_gfx.WorldPickResult,
    pub dispatched_to_panel: bool,
    pub action: sp.SettingsActionResult,
    pub snapshot_frame_seq: u64,
}

pub struct WorldFrameReport {
    pub ok: bool,
    pub error_stage: i32,
    pub frame_index: u64,
    pub scene_width: u32,
    pub scene_height: u32,
    pub ui_width: u32,
    pub ui_height: u32,
    pub degraded_missing_glyphs: u64,
    pub gpu_ready_glyphs: u32,
    pub prepass_uploads_this_frame: u64,
    pub in_pass_uploads: u64,
    pub frame_time_us: u64,
    pub rgba_pixels: Vec<u8>,
}

impl WorldFrameReport {
    pub fn failed(stage: i32) -> WorldFrameReport {
        return WorldFrameReport {
            ok: false,
            error_stage: stage,
            frame_index: 0u64,
            scene_width: 0u32,
            scene_height: 0u32,
            ui_width: 0u32,
            ui_height: 0u32,
            degraded_missing_glyphs: 0u64,
            gpu_ready_glyphs: 0u32,
            prepass_uploads_this_frame: 0u64,
            in_pass_uploads: 0u64,
            frame_time_us: 0u64,
            rgba_pixels: Vec.new(),
        };
    }
}

pub struct WorldPanel3DSession {
    pub initialized: bool,
    pub host: wctx.WorldSceneContext,
    pub zui: zui_vk.ZuiVulkanRenderer,
    pub workbench: sp.SettingsWorkbench,
    pub dev_state: zui_gfx.DeviceState,
    pub root_id: zui_abi.RootId,
    pub surface_id: zui_abi.SurfaceId,
    pub device_id: zui_abi.DeviceId,

    pub panel: zui_gfx.WorldPanel3D,
    pub occluders: Vec<zui_gfx.Aabb3>,
    pub cam_eye: zui_gfx.Vec3,
    pub cam_target: zui_gfx.Vec3,
    pub cam_up: zui_gfx.Vec3,
    pub fov_y_rad: f64,
    pub near_z: f64,
    pub far_z: f64,
    pub last_visible_pick: VisibleFramePickSnapshot,

    pub env_rev: u64,
    pub frames_rendered: u64,
    pub next_pointer_seq: u64,
    pub next_timestamp_ns: u64,
    pub occluded_clicks_rejected: u64,
    pub panel_clicks_dispatched: u64,
    pub freetype_active: bool,
}

impl WorldPanel3DSession {
    pub fn create(shader_dir: [u8]^) -> WorldPanel3DSession {
        let ui_w: u32 = 560u32;
        let ui_h: u32 = 420u32;
        let scene_w: u32 = 768u32;
        let scene_h: u32 = 480u32;

        // Angled 3D World-Space UI Panel (4:3 aspect matching 560x420 logical UI)
        let panel = zui_gfx.WorldPanel3D.from_yaw(
            zui_gfx.Vec3.new(0.0, 0.15, 0.0),
            0.22,
            2.4,
            1.8,
            f64(ui_w),
            f64(ui_h),
            false
        );

        // Foreground 3D copper occluder pillar positioned strictly in front of the left side of the panel
        let fg_pillar = zui_gfx.Aabb3.new(
            zui_gfx.Vec3.new(-0.88, -1.15, 0.85),
            zui_gfx.Vec3.new(-0.46, 1.20, 1.25)
        );
        var occs: Vec<zui_gfx.Aabb3> = Vec.new();
        occs.push(fg_pillar);

        var host = wctx.WorldSceneContext.create(ui_w, ui_h, scene_w, scene_h, panel, fg_pillar, shader_dir);
        let root_id = zui_abi.RootId.new(40u64, 1u64);
        let surf_id = zui_abi.SurfaceId.new(40u64, 1u64);
        let dev_id = zui_abi.DeviceId.new(1u64, 1u64);
        var dev_state = zui_gfx.DeviceState.new(dev_id);
        dev_state.attach_surface(surf_id);

        // Mount the EXACT SAME `zui_settings_panel.SettingsWorkbench` ONCE!
        var fonts = zpl.create_linux_font_registry();
        let ft_active = fonts.has_freetype();
        var wb = sp.SettingsWorkbench.new_with_fonts(root_id, fonts);

        let zui = if host.ready {
            host.create_borrowed_zui_renderer(shader_dir)
        } else {
            zui_vk.ZuiVulkanRenderer.init_borrowed(
                c_null(), c_null(), zui_vk.VkMemoryPropsRaw.zero(), 0u64,
                zui_vk.vk_format_r8g8b8a8_srgb(), shader_dir
            )
        };
        let ok = host.ready && zui.initialized;

        return WorldPanel3DSession {
            initialized: ok,
            host: host,
            zui: zui,
            workbench: wb,
            dev_state: dev_state,
            root_id: root_id,
            surface_id: surf_id,
            device_id: dev_id,
            panel: panel,
            occluders: occs,
            cam_eye: zui_gfx.Vec3.new(0.0, 0.25, 3.15),
            cam_target: zui_gfx.Vec3.new(0.0, 0.12, 0.0),
            cam_up: zui_gfx.Vec3.new(0.0, 1.0, 0.0),
            fov_y_rad: 0.7853981633974483, // 45 deg
            near_z: 0.1,
            far_z: 50.0,
            last_visible_pick: VisibleFramePickSnapshot.empty(),
            env_rev: 1u64,
            frames_rendered: 0u64,
            next_pointer_seq: 1u64,
            next_timestamp_ns: 1000u64,
            occluded_clicks_rejected: 0u64,
            panel_clicks_dispatched: 0u64,
            freetype_active: ft_active,
        };
    }

    pub fn ui_layout_env(self^) -> zui_abi.LayoutEnv {
        return zui_abi.LayoutEnv.desktop(
            self.panel.logical_width,
            self.panel.logical_height,
            1.0,
            self.env_rev
        );
    }

    pub fn view_proj(self^) -> zui_gfx.Mat4 {
        let aspect = f64(self.host.scene_width) / f64(self.host.scene_height);
        let proj = zui_gfx.Mat4.perspective_vk(self.fov_y_rad, aspect, self.near_z, self.far_z);
        let view = zui_gfx.Mat4.look_at(self.cam_eye, self.cam_target, self.cam_up);
        return proj.mul(view);
    }

    // Mutates pending camera parameters for the NEXT `render_frame()`.
    // Intentionally does NOT update `self.last_visible_pick` until that frame finishes rendering.
    pub fn set_camera(self~, eye: zui_gfx.Vec3, target: zui_gfx.Vec3) {
        self.cam_eye = eye;
        self.cam_target = target;
    }

    // Projects a panel logical coordinate onto screen space using ONLY the last actually
    // rendered & presented visible frame snapshot (`self.last_visible_pick`).
    pub fn project_panel_logical_to_screen(self^, lx: f64, ly: f64) -> zui_gfx.ScreenProjectResult {
        return self.last_visible_pick.project_panel_logical_to_screen(lx, ly);
    }

    // Projects a panel logical coordinate using the pending (potentially unrendered) camera/panel.
    // Useful for diagnostics and testing stale-camera rejection before `render_frame()`.
    pub fn project_pending_panel_logical_to_screen(self^, lx: f64, ly: f64) -> zui_gfx.ScreenProjectResult {
        let wp = self.panel.logical_to_world(lx, ly);
        return zui_gfx.project_world_point_to_screen(
            wp,
            self.view_proj(),
            f64(self.host.scene_width),
            f64(self.host.scene_height)
        );
    }

    fn capture_visible_frame_pick_snapshot(self~, rendered_vp: zui_gfx.Mat4) {
        rendered_vp.invert() match {
            Option.Some(inv_vp) => {
                var occs_copy: Vec<zui_gfx.Aabb3> = Vec.new();
                let occs = self.occluders.as_slice();
                let _ = occs_copy.reserve(occs.len());
                var i: i64 = 0;
                while i < occs.len() {
                    occs_copy.push(occs[i]);
                    i += 1;
                }
                self.last_visible_pick = VisibleFramePickSnapshot {
                    valid: true,
                    frame_seq: self.frames_rendered,
                    scene_width: self.host.scene_width,
                    scene_height: self.host.scene_height,
                    camera_eye: self.cam_eye,
                    camera_target: self.cam_target,
                    view_proj: rendered_vp,
                    inv_view_proj: inv_vp,
                    panel: self.panel,
                    occluders: occs_copy,
                };
            }
            Option.None() => {
                self.last_visible_pick = VisibleFramePickSnapshot.empty();
            }
        };
    }

    pub fn node_rect(self~, node_id: u64) -> zui_abi.RectF {
        let env = self.ui_layout_env();
        if self.workbench.pending_layout {
            let _ = self.workbench.sync_state(env^, true);
        }
        let idx = self.workbench.tree.find_index_by_node_id(node_id);
        if idx < 0 {
            return zui_abi.RectF.zero();
        }
        return self.workbench.tree.nodes.as_slice()[idx].rect;
    }

    // Shoots a genuine 3D world ray from screen pixel `(px, py)` STRICTLY against
    // `self.last_visible_pick` (the last actually rendered & presented frame's camera,
    // panel transform, and 3D AABB occluders — NEVER pending unrendered camera state!):
    //   - If no visible frame has been presented yet (`!self.last_visible_pick.valid`): REJECTS cleanly
    //   - If occluded (`occluder_t < panel_t`): REJECTS click cleanly (0 state mutation on SettingsWorkbench!)
    //   - If unoccluded hit: converts `(u, v) -> (logical_x, logical_y)` and dispatches real pointer
    //     press + release into `self.workbench`!
    pub fn dispatch_screen_click(self~, px: f64, py: f64) -> WorldClickOutcome {
        if !self.last_visible_pick.valid {
            return WorldClickOutcome {
                pick: zui_gfx.WorldPickResult.miss(),
                dispatched_to_panel: false,
                action: sp.SettingsActionResult.none(),
                snapshot_frame_seq: 0u64,
            };
        }
        let snap_seq = self.last_visible_pick.frame_seq;
        let pick = self.last_visible_pick.pick_screen_pixel(px, py);
        if pick.occluded {
            self.occluded_clicks_rejected += 1u64;
            return WorldClickOutcome {
                pick: pick,
                dispatched_to_panel: false,
                action: sp.SettingsActionResult.none(),
                snapshot_frame_seq: snap_seq,
            };
        }
        if !pick.hit_panel {
            return WorldClickOutcome {
                pick: pick,
                dispatched_to_panel: false,
                action: sp.SettingsActionResult.none(),
                snapshot_frame_seq: snap_seq,
            };
        }

        let env = zui_abi.LayoutEnv.desktop(
            self.last_visible_pick.panel.logical_width,
            self.last_visible_pick.panel.logical_height,
            1.0,
            self.env_rev
        );
        let pt = zui_abi.PointF.new(pick.logical_x, pick.logical_y);
        let seq = self.next_pointer_seq;
        self.next_pointer_seq += 1u64;
        let ts = self.next_timestamp_ns;
        self.next_timestamp_ns += 50u64;

        let _ = self.workbench.handle_pointer_event(
            zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, pt, self.env_rev, seq, ts, 1u32),
            env^
        );
        let act = self.workbench.handle_pointer_event(
            zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, pt, self.env_rev, seq, ts + 20u64, 0u32),
            env^
        );
        self.panel_clicks_dispatched += 1u64;
        return WorldClickOutcome {
            pick: pick,
            dispatched_to_panel: true,
            action: act,
            snapshot_frame_seq: snap_seq,
        };
    }

    pub fn render_frame(self~) -> WorldFrameReport {
        if !self.initialized { return WorldFrameReport.failed(1); }
        let t0 = zui_vk.monotonic_now_ns();
        let env = self.ui_layout_env();

        // 1. Build live DrawList from the shared persistent `SettingsWorkbench`
        var dl = self.workbench.build_draw_list(env^);
        // Subtle crisp cyan border around the 560x420 panel texture edges
        let frame_col = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(64u8, 196u8, 245u8, 255u8));
        dl.stroke_rect(
            zui_abi.RectF.new(1.0, 1.0, self.panel.logical_width - 2.0, self.panel.logical_height - 2.0),
            zui_abi.CornerRadiiF.all(4.0),
            2.0,
            frame_col
        );

        // 2. Plan & issue GFX ticket
        let vp_ui = zui_abi.RectF.new(0.0, 0.0, self.panel.logical_width, self.panel.logical_height);
        let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
        let opts = zui_gfx.PrepareOptions.borrowed_hud(self.root_id, self.surface_id, self.device_id, vp_ui, 1.0);
        let pf = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts);
        if !zui_gfx.prepared_status_eq(pf.status, zui_gfx.PreparedStatus.Ready) {
            return WorldFrameReport.failed(2);
        }
        let ticket_id = self.dev_state.begin_plan_ticket(pf.passes^, 1u64) match {
            .ok(t) => t.ticket_id,
            .err(_) => { return WorldFrameReport.failed(3); }
        };

        // 3. Begin single command buffer & run ZUI pre-pass glyph atlas upload strictly OUTSIDE render passes
        if !self.host.begin_frame_cmd() { return WorldFrameReport.failed(4); }
        let prep = self.zui.prepare_frame_before_pass(
            self.host.cmd_buf_handle(),
            dl^,
            self.panel.logical_width,
            self.panel.logical_height,
            1.0,
            ticket_id,
            true
        );
        if !prep.valid { return WorldFrameReport.failed(5); }

        // 4. Pass 1: Render live `SettingsWorkbench` into sampleable 560x420 R8G8B8A8_SRGB texture
        //    (render pass finalLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL, ZERO extra copy!)
        self.host.begin_ui_texture_pass();
        if !self.zui.record_into_borrowed_render_pass(
            self.host.cmd_buf_handle(),
            self.host.ui_width,
            self.host.ui_height,
            prep^
        ) {
            let _ = self.zui.cancel_prepared_frame(prep.lease);
            return WorldFrameReport.failed(6);
        }
        self.host.end_render_pass();

        // 5. Pass 2: Render 3D perspective world scene (768x480 R8G8B8A8_SRGB + D32_SFLOAT depth):
        //    Draws floor & foreground copper occluder pillar FIRST, then angled textured 3D UI panel SECOND!
        let rendered_vp = self.view_proj();
        self.host.render_3d_world_pass(rendered_vp);

        // 6. Copy 3D scene color target -> readback buffer, submit ONCE, wait fence, reclaim slot & ticket!
        if !self.dev_state.submit_ticket(ticket_id) {
            let _ = self.zui.cancel_prepared_frame(prep.lease);
            return WorldFrameReport.failed(7);
        }
        if !self.host.copy_submit_and_wait(self.zui~, prep.lease) {
            return WorldFrameReport.failed(8);
        }
        let _ = self.dev_state.complete_ticket(ticket_id);
        self.frames_rendered += 1u64;

        // 7. Capture immutable visible-frame picking snapshot ONLY AFTER GPU submission & presentation finish!
        self.capture_visible_frame_pick_snapshot(rendered_vp);

        let rgba = self.host.readback_scene_rgba();
        let t1 = zui_vk.monotonic_now_ns();
        return WorldFrameReport {
            ok: true,
            error_stage: 0,
            frame_index: self.frames_rendered,
            scene_width: self.host.scene_width,
            scene_height: self.host.scene_height,
            ui_width: self.host.ui_width,
            ui_height: self.host.ui_height,
            degraded_missing_glyphs: prep.degraded_missing_glyphs,
            gpu_ready_glyphs: prep.gpu_ready_glyphs,
            prepass_uploads_this_frame: prep.prepass_uploads_this_frame,
            in_pass_uploads: self.zui.in_pass_uploads_count,
            frame_time_us: if t1 >= t0 { (t1 - t0) / 1000u64 } else { 0u64 },
            rgba_pixels: rgba,
        };
    }

    pub fn shutdown(self~) -> zui_vk.RendererDestroyStatus {
        self.last_visible_pick = VisibleFramePickSnapshot.empty();
        let st = self.zui.try_destroy();
        let _ = self.host.destroy();
        self.initialized = false;
        return st;
    }
}

// ============================================================================
// 5-Frame Interactive World-Space 3D UI Panel Scenario & Verification
//   (Frame 4 renders the orbited camera FIRST so `last_visible_pick` reflects
//    the presented perspective before dispatching the Frame 4->5 theme click!)
// ============================================================================

pub struct WorldSessionSummary {
    pub ok: bool,
    pub error_stage: i32,
    pub scene_width: u32,
    pub scene_height: u32,
    pub ui_width: u32,
    pub ui_height: u32,
    pub adapter_name: Vec<u8>,
    pub execution_tier: Vec<u8>,

    // Frame 1 pixel probes (hardware D32_SFLOAT depth test proof!)
    pub f1_sky_px: zui_vk.RgbaPixel,
    pub f1_occluded_px: zui_vk.RgbaPixel,
    pub f1_unoccluded_panel_px: zui_vk.RgbaPixel,
    pub f1_unoccluded_slider_px: zui_vk.RgbaPixel,
    pub f1_degraded_glyphs: u64,
    pub f1_gpu_ready_glyphs: u32,

    // Frame 2 occluded raycast click rejection
    pub f2_click_occluded: bool,
    pub f2_click_hit_panel: bool,
    pub f2_occluder_t: f64,
    pub f2_panel_t: f64,
    pub f2_high_refresh_unchanged: bool,
    pub f2_diff_vs_f1: i64,

    // Frame 3 unoccluded raycast click -> live 3D texture update
    pub f3_click_hit_panel: bool,
    pub f3_click_occluded: bool,
    pub f3_roundtrip_err_px: f64,
    pub f3_high_refresh_after: bool,
    pub f3_diff_vs_f1: i64,
    pub f3_occluded_pillar_px: zui_vk.RgbaPixel,
    pub f3_degraded_glyphs: u64,

    // Frame 4->5 orbited camera rendered FIRST, then unoccluded raycast click -> light theme
    pub f4_pre_render_snapshot_seq: u64,
    pub f4_post_render_snapshot_seq: u64,
    pub f4_click_snapshot_seq: u64,
    pub f4_orbited_view_degraded_glyphs: u64,
    pub f4_dark_theme_before_click: bool,
    pub f4_click_hit_panel: bool,
    pub f4_click_occluded: bool,
    pub f4_roundtrip_err_px: f64,
    pub f4_dark_theme_after: bool,
    pub f4_high_refresh_still_on: bool,
    pub f4_unoccluded_panel_px: zui_vk.RgbaPixel,
    pub f4_degraded_glyphs: u64,

    // Routing & GPU lifecycle invariants
    pub occluded_clicks_rejected: u64,
    pub panel_clicks_dispatched: u64,
    pub submitted_frames: u64,
    pub completed_frames: u64,
    pub reclaimed_slots: u64,
    pub in_flight_at_shutdown: i64,
    pub host_queue_submits: u64,
    pub gfx_completed_tickets: u64,
    pub gfx_active_slots: i64,
    pub zui_devices_created: u64,
    pub zui_queues_submitted: u64,
    pub zui_render_passes_ended: u64,
    pub in_pass_uploads_total: u64,
    pub destroy_status_destroyed: bool,
    pub destroyed_gpu_resources: bool,
    pub host_handles_destroyed: bool,
    pub workbench_tree_rebuilds: u64,
}

impl WorldSessionSummary {
    pub fn failed(stage: i32) -> WorldSessionSummary {
        let z = zui_vk.RgbaPixel { r: 0u8, g: 0u8, b: 0u8, a: 0u8 };
        return WorldSessionSummary {
            ok: false,
            error_stage: stage,
            scene_width: 0u32,
            scene_height: 0u32,
            ui_width: 0u32,
            ui_height: 0u32,
            adapter_name: Vec.new(),
            execution_tier: Vec.new(),
            f1_sky_px: z,
            f1_occluded_px: z,
            f1_unoccluded_panel_px: z,
            f1_unoccluded_slider_px: z,
            f1_degraded_glyphs: 0u64,
            f1_gpu_ready_glyphs: 0u32,
            f2_click_occluded: false,
            f2_click_hit_panel: false,
            f2_occluder_t: 0.0,
            f2_panel_t: 0.0,
            f2_high_refresh_unchanged: false,
            f2_diff_vs_f1: 0,
            f3_click_hit_panel: false,
            f3_click_occluded: false,
            f3_roundtrip_err_px: 0.0,
            f3_high_refresh_after: false,
            f3_diff_vs_f1: 0,
            f3_occluded_pillar_px: z,
            f3_degraded_glyphs: 0u64,
            f4_pre_render_snapshot_seq: 0u64,
            f4_post_render_snapshot_seq: 0u64,
            f4_click_snapshot_seq: 0u64,
            f4_orbited_view_degraded_glyphs: 0u64,
            f4_dark_theme_before_click: false,
            f4_click_hit_panel: false,
            f4_click_occluded: false,
            f4_roundtrip_err_px: 0.0,
            f4_dark_theme_after: true,
            f4_high_refresh_still_on: false,
            f4_unoccluded_panel_px: z,
            f4_degraded_glyphs: 0u64,
            occluded_clicks_rejected: 0u64,
            panel_clicks_dispatched: 0u64,
            submitted_frames: 0u64,
            completed_frames: 0u64,
            reclaimed_slots: 0u64,
            in_flight_at_shutdown: -1,
            host_queue_submits: 0u64,
            gfx_completed_tickets: 0u64,
            gfx_active_slots: -1,
            zui_devices_created: 0u64,
            zui_queues_submitted: 0u64,
            zui_render_passes_ended: 0u64,
            in_pass_uploads_total: 0u64,
            destroy_status_destroyed: false,
            destroyed_gpu_resources: false,
            host_handles_destroyed: false,
            workbench_tree_rebuilds: 0u64,
        };
    }
}

fn export_ppm_if_requested(out_dir: [u8]^, filename: [u8]^, rgba: [u8]^, w: u32, h: u32) -> bool {
    if out_dir.len() == 0 { return true; }
    let full = join_out_path(out_dir, filename);
    return zui_vk.write_display_ppm(
        rgba, w, h, zui_vk.TargetColorEncoding.Srgb8, zui_vk.TargetChannelOrder.Rgba, full.as_slice()
    );
}

pub fn run_world_space_3d_panel_session(shader_dir: [u8]^, out_dir: [u8]^) -> WorldSessionSummary {
    var sess = WorldPanel3DSession.create(shader_dir);
    if !sess.initialized {
        let _ = sess.shutdown();
        return WorldSessionSummary.failed(1);
    }

    let adapter_name = clone_bytes(sess.host.adapter.device_name.as_slice());
    let exec_tier = clone_bytes(sess.host.adapter.execution_tier_label());
    let sw = sess.host.scene_width;
    let sh = sess.host.scene_height;
    let uw = sess.host.ui_width;
    let uh = sess.host.ui_height;

    // ------------------------------------------------------------------------
    // Frame 1: Initial perspective view (3D angled SettingsWorkbench + copper pillar)
    // ------------------------------------------------------------------------
    let f1 = sess.render_frame();
    if !f1.ok { let _ = sess.shutdown(); return WorldSessionSummary.failed(10 + f1.error_stage); }
    if !export_ppm_if_requested(out_dir, "world_frame1_initial.ppm", f1.rgba_pixels.as_slice(), sw, sh) {
        let _ = sess.shutdown();
        return WorldSessionSummary.failed(19);
    }

    // Query exact SettingsWorkbench control rects
    let hr_rect = sess.node_rect(sess.workbench.high_refresh_switch_node_id);
    let sl_rect = sess.node_rect(sess.workbench.slider_bar_node_id);
    let theme_rect = sess.node_rect(sess.workbench.theme_btn_node_id);

    // Project key logical points onto the 768x480 screen for pixel verification
    let occ_lx = hr_rect.x + 32.0; // Left side of high_refresh_switch (strictly behind copper pillar!)
    let occ_ly = hr_rect.y + hr_rect.h * 0.5;
    let sp_occ = sess.project_panel_logical_to_screen(occ_lx, occ_ly);
    let sp_panel_bg = sess.project_panel_logical_to_screen(470.0, 290.0);
    let sp_slider = sess.project_panel_logical_to_screen(sl_rect.x + sl_rect.w * 0.75, sl_rect.y + sl_rect.h * 0.5);
    if !sp_occ.visible || !sp_panel_bg.visible || !sp_slider.visible {
        let _ = sess.shutdown();
        return WorldSessionSummary.failed(20);
    }

    let f1_sky_px = sample_rgba(f1.rgba_pixels.as_slice(), sw, sh, 16u32, 16u32);
    let f1_occ_px = sample_rgba(f1.rgba_pixels.as_slice(), sw, sh, u32(zui_abi.f64_floor(sp_occ.px)), u32(zui_abi.f64_floor(sp_occ.py)));
    let f1_bg_px = sample_rgba(f1.rgba_pixels.as_slice(), sw, sh, u32(zui_abi.f64_floor(sp_panel_bg.px)), u32(zui_abi.f64_floor(sp_panel_bg.py)));
    let f1_sl_px = sample_rgba(f1.rgba_pixels.as_slice(), sw, sh, u32(zui_abi.f64_floor(sp_slider.px)), u32(zui_abi.f64_floor(sp_slider.py)));

    // ------------------------------------------------------------------------
    // Frame 2: Depth-Occluded Raycast Click (MUST BE REJECTED!)
    //   Click screen pixel `(sp_occ.px, sp_occ.py)` where the copper pillar occludes
    //   the left side of `high_refresh_switch`: MUST be blocked by AABB occlusion
    //   (`occluded == true, hit_panel == false, occluder_t < panel_t`) and leave
    //   `SettingsWorkbench` 100% unchanged!
    // ------------------------------------------------------------------------
    let click2 = sess.dispatch_screen_click(sp_occ.px, sp_occ.py);
    let hr_after_f2 = sess.workbench.is_high_refresh_enabled();
    let f2 = sess.render_frame();
    if !f2.ok { let _ = sess.shutdown(); return WorldSessionSummary.failed(30 + f2.error_stage); }
    if !export_ppm_if_requested(out_dir, "world_frame2_occluded_click.ppm", f2.rgba_pixels.as_slice(), sw, sh) {
        let _ = sess.shutdown();
        return WorldSessionSummary.failed(39);
    }
    let f2_diff_vs_f1 = count_diff_pixels(f1.rgba_pixels.as_slice(), f2.rgba_pixels.as_slice(), sw, sh, 8);

    // ------------------------------------------------------------------------
    // Frame 3: Unoccluded Raycast Click on `high_refresh_switch` Center -> Live 3D Texture Update!
    // ------------------------------------------------------------------------
    let hr_cx = hr_rect.x + hr_rect.w * 0.5;
    let hr_cy = hr_rect.y + hr_rect.h * 0.5;
    let sp_hr = sess.project_panel_logical_to_screen(hr_cx, hr_cy);
    if !sp_hr.visible { let _ = sess.shutdown(); return WorldSessionSummary.failed(40); }
    let click3 = sess.dispatch_screen_click(sp_hr.px, sp_hr.py);
    let f3_err = zui_abi.f64_abs(click3.pick.logical_x - hr_cx) + zui_abi.f64_abs(click3.pick.logical_y - hr_cy);
    let hr_after_f3 = sess.workbench.is_high_refresh_enabled();

    let f3 = sess.render_frame();
    if !f3.ok { let _ = sess.shutdown(); return WorldSessionSummary.failed(50 + f3.error_stage); }
    if !export_ppm_if_requested(out_dir, "world_frame3_toggled_120hz.ppm", f3.rgba_pixels.as_slice(), sw, sh) {
        let _ = sess.shutdown();
        return WorldSessionSummary.failed(59);
    }
    let f3_diff_vs_f1 = count_diff_pixels(f1.rgba_pixels.as_slice(), f3.rgba_pixels.as_slice(), sw, sh, 8);
    let f3_occ_px = sample_rgba(f3.rgba_pixels.as_slice(), sw, sh, u32(zui_abi.f64_floor(sp_occ.px)), u32(zui_abi.f64_floor(sp_occ.py)));

    // ------------------------------------------------------------------------
    // Frame 4: Camera Orbit -> RENDER the new perspective FIRST so `last_visible_pick`
    //          updates to the presented orbited frame BEFORE any click!
    // ------------------------------------------------------------------------
    sess.set_camera(zui_gfx.Vec3.new(1.15, 0.42, 2.95), zui_gfx.Vec3.new(0.0, 0.12, 0.0));
    let f4_pre_snap_seq = sess.last_visible_pick.frame_seq;
    let f4_view = sess.render_frame();
    if !f4_view.ok { let _ = sess.shutdown(); return WorldSessionSummary.failed(60 + f4_view.error_stage); }
    if !export_ppm_if_requested(out_dir, "world_frame4_orbited_view.ppm", f4_view.rgba_pixels.as_slice(), sw, sh) {
        let _ = sess.shutdown();
        return WorldSessionSummary.failed(69);
    }
    let f4_post_snap_seq = sess.last_visible_pick.frame_seq;
    let dark_before_click = sess.workbench.is_dark_theme();

    // ------------------------------------------------------------------------
    // Frame 5: Click `theme_btn` on the visible orbited Frame 4 -> Light Theme + Clean Teardown!
    // ------------------------------------------------------------------------
    let th_cx = theme_rect.x + theme_rect.w * 0.5;
    let th_cy = theme_rect.y + theme_rect.h * 0.5;
    let sp_th = sess.project_panel_logical_to_screen(th_cx, th_cy);
    if !sp_th.visible { let _ = sess.shutdown(); return WorldSessionSummary.failed(70); }
    let click4 = sess.dispatch_screen_click(sp_th.px, sp_th.py);
    let f4_err = zui_abi.f64_abs(click4.pick.logical_x - th_cx) + zui_abi.f64_abs(click4.pick.logical_y - th_cy);
    let dark_after_f4 = sess.workbench.is_dark_theme();
    let hr_still_on = sess.workbench.is_high_refresh_enabled();

    let f5 = sess.render_frame();
    if !f5.ok { let _ = sess.shutdown(); return WorldSessionSummary.failed(80 + f5.error_stage); }
    if !export_ppm_if_requested(out_dir, "world_frame5_orbited_light.ppm", f5.rgba_pixels.as_slice(), sw, sh) {
        let _ = sess.shutdown();
        return WorldSessionSummary.failed(89);
    }
    let sp_bg4 = sess.project_panel_logical_to_screen(470.0, 290.0);
    let f4_bg_px = sample_rgba(f5.rgba_pixels.as_slice(), sw, sh, u32(zui_abi.f64_floor(sp_bg4.px)), u32(zui_abi.f64_floor(sp_bg4.py)));

    // Capture lifecycle telemetry right before & after clean shutdown
    let in_flight_pre = sess.zui.in_flight_slot_count();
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
    let occ_rej = sess.occluded_clicks_rejected;
    let pan_disp = sess.panel_clicks_dispatched;
    let wb_rebuilds = sess.workbench.tree_rebuilds;

    let destroy_st = sess.shutdown();
    let destroy_ok = zui_vk.renderer_destroy_status_eq(destroy_st, zui_vk.RendererDestroyStatus.Destroyed);

    return WorldSessionSummary {
        ok: true,
        error_stage: 0,
        scene_width: sw,
        scene_height: sh,
        ui_width: uw,
        ui_height: uh,
        adapter_name: adapter_name,
        execution_tier: exec_tier,
        f1_sky_px: f1_sky_px,
        f1_occluded_px: f1_occ_px,
        f1_unoccluded_panel_px: f1_bg_px,
        f1_unoccluded_slider_px: f1_sl_px,
        f1_degraded_glyphs: f1.degraded_missing_glyphs,
        f1_gpu_ready_glyphs: f1.gpu_ready_glyphs,
        f2_click_occluded: click2.pick.occluded,
        f2_click_hit_panel: click2.pick.hit_panel,
        f2_occluder_t: click2.pick.occluder_t,
        f2_panel_t: click2.pick.panel_t,
        f2_high_refresh_unchanged: !hr_after_f2,
        f2_diff_vs_f1: f2_diff_vs_f1,
        f3_click_hit_panel: click3.pick.hit_panel,
        f3_click_occluded: click3.pick.occluded,
        f3_roundtrip_err_px: f3_err,
        f3_high_refresh_after: hr_after_f3,
        f3_diff_vs_f1: f3_diff_vs_f1,
        f3_occluded_pillar_px: f3_occ_px,
        f3_degraded_glyphs: f3.degraded_missing_glyphs,
        f4_pre_render_snapshot_seq: f4_pre_snap_seq,
        f4_post_render_snapshot_seq: f4_post_snap_seq,
        f4_click_snapshot_seq: click4.snapshot_frame_seq,
        f4_orbited_view_degraded_glyphs: f4_view.degraded_missing_glyphs,
        f4_dark_theme_before_click: dark_before_click,
        f4_click_hit_panel: click4.pick.hit_panel,
        f4_click_occluded: click4.pick.occluded,
        f4_roundtrip_err_px: f4_err,
        f4_dark_theme_after: dark_after_f4,
        f4_high_refresh_still_on: hr_still_on,
        f4_unoccluded_panel_px: f4_bg_px,
        f4_degraded_glyphs: f5.degraded_missing_glyphs,
        occluded_clicks_rejected: occ_rej,
        panel_clicks_dispatched: pan_disp,
        submitted_frames: submitted,
        completed_frames: completed,
        reclaimed_slots: reclaimed,
        in_flight_at_shutdown: in_flight_pre,
        host_queue_submits: host_submits,
        gfx_completed_tickets: gfx_done,
        gfx_active_slots: gfx_active,
        zui_devices_created: zui_devs,
        zui_queues_submitted: zui_subs,
        zui_render_passes_ended: zui_ends,
        in_pass_uploads_total: in_pass_ups,
        destroy_status_destroyed: destroy_ok,
        destroyed_gpu_resources: sess.zui.destroyed_gpu_resources,
        host_handles_destroyed: sess.host.destroyed_vulkan_handles,
        workbench_tree_rebuilds: wb_rebuilds,
    };
}

pub fn verify_world_session_summary(s: WorldSessionSummary^) -> i32 {
    if !s.ok { return 1; }
    // 1. Strict GPU lifecycle & zero authority violations (5 frames: initial, occluded, 120Hz, orbited view, orbited light)
    if s.zui_devices_created != 0u64 || s.zui_queues_submitted != 0u64 || s.zui_render_passes_ended != 0u64 {
        return 2;
    }
    if s.in_pass_uploads_total != 0u64 { return 3; }
    if s.submitted_frames != 5u64 || s.completed_frames != 5u64 || s.reclaimed_slots != 5u64 { return 4; }
    if s.host_queue_submits != 5u64 || s.in_flight_at_shutdown != 0 { return 5; }
    if s.gfx_completed_tickets != 5u64 || s.gfx_active_slots != 0 { return 6; }
    if !s.destroy_status_destroyed || !s.destroyed_gpu_resources || !s.host_handles_destroyed { return 7; }
    if s.workbench_tree_rebuilds != 1u64 { return 8; } // Single persistent SettingsWorkbench mounted once!

    // 2. Frame 1: Hardware D32_SFLOAT depth test + live textured UI verification
    if !pixel_near(s.f1_sky_px, 14u8, 20u8, 36u8, 4) { return 10; }
    // Occluded pixel MUST show copper pillar (~235, 118, 42), proving GPU depth buffer rejected UI panel drawn AFTER pillar!
    if !pixel_near(s.f1_occluded_px, 235u8, 118u8, 42u8, 12) { return 11; }
    // Unoccluded panel background MUST show SettingsWorkbench dark panel (~21, 27, 36)
    if !pixel_near(s.f1_unoccluded_panel_px, 21u8, 27u8, 36u8, 12) { return 12; }
    // Unoccluded slider bar MUST show SettingsWorkbench accent blue (~0, 105, 205)
    if s.f1_unoccluded_slider_px.b < 160u8 || s.f1_unoccluded_slider_px.r > 50u8 { return 13; }
    if s.f1_degraded_glyphs != 0u64 || s.f1_gpu_ready_glyphs < 10u32 { return 14; }

    // 3. Frame 2: Occluded raycast click rejected!
    if !s.f2_click_occluded || s.f2_click_hit_panel { return 20; }
    if s.f2_occluder_t <= 0.0 || s.f2_occluder_t >= s.f2_panel_t { return 21; }
    if !s.f2_high_refresh_unchanged { return 22; }
    if s.f2_diff_vs_f1 != 0 { return 23; }

    // 4. Frame 3: Unoccluded raycast click toggles 120Hz & visibly updates 3D quad while pillar stays intact!
    if !s.f3_click_hit_panel || s.f3_click_occluded { return 30; }
    if s.f3_roundtrip_err_px > 0.5 { return 31; }
    if !s.f3_high_refresh_after { return 32; }
    if s.f3_diff_vs_f1 < 20 { return 33; }
    if !pixel_near(s.f3_occluded_pillar_px, 235u8, 118u8, 42u8, 12) { return 34; }
    if s.f3_degraded_glyphs != 0u64 { return 35; }

    // 5. Frame 4->5: Orbited camera rendered FIRST (snapshot seq 3 -> 4), then click flips to light theme & keeps 120Hz!
    if s.f4_pre_render_snapshot_seq != 3u64 || s.f4_post_render_snapshot_seq != 4u64 || s.f4_click_snapshot_seq != 4u64 {
        return 39;
    }
    if s.f4_orbited_view_degraded_glyphs != 0u64 || !s.f4_dark_theme_before_click { return 38; }
    if !s.f4_click_hit_panel || s.f4_click_occluded { return 40; }
    if s.f4_roundtrip_err_px > 0.5 { return 41; }
    if s.f4_dark_theme_after || !s.f4_high_refresh_still_on { return 42; }
    // Light theme panel background is bright (> 200 luma per channel!)
    if s.f4_unoccluded_panel_px.r < 200u8 || s.f4_unoccluded_panel_px.g < 200u8 || s.f4_unoccluded_panel_px.b < 200u8 {
        return 43;
    }
    if s.f4_degraded_glyphs != 0u64 { return 44; }
    if s.occluded_clicks_rejected != 1u64 || s.panel_clicks_dispatched != 2u64 { return 45; }

    return 0;
}

fn print_summary(s: WorldSessionSummary^) {
    let _ = io.println("=== ZUI W2 World-Space 3D UI Panel & Raycast Occlusion ===");
    var l0: Vec<u8> = Vec.new();
    push_bytes(l0~, "  adapter: "); push_bytes(l0~, s.adapter_name.as_slice());
    push_bytes(l0~, " | tier: "); push_bytes(l0~, s.execution_tier.as_slice());
    let _ = io.println(l0.as_slice());

    var l1: Vec<u8> = Vec.new();
    push_bytes(l1~, "  targets: ui_tex="); push_u64(l1~, u64(s.ui_width)); push_bytes(l1~, "x"); push_u64(l1~, u64(s.ui_height));
    push_bytes(l1~, " (R8G8B8A8_SRGB sampleable) -> scene_3d="); push_u64(l1~, u64(s.scene_width)); push_bytes(l1~, "x"); push_u64(l1~, u64(s.scene_height));
    push_bytes(l1~, " (R8G8B8A8_SRGB + D32_SFLOAT depth)");
    let _ = io.println(l1.as_slice());

    var l2: Vec<u8> = Vec.new();
    push_bytes(l2~, "  frame1_pixels: sky="); push_rgb(l2~, s.f1_sky_px);
    push_bytes(l2~, " occluded_pillar="); push_rgb(l2~, s.f1_occluded_px);
    push_bytes(l2~, " panel_bg="); push_rgb(l2~, s.f1_unoccluded_panel_px);
    push_bytes(l2~, " slider="); push_rgb(l2~, s.f1_unoccluded_slider_px);
    push_bytes(l2~, " gpu_glyphs="); push_u64(l2~, u64(s.f1_gpu_ready_glyphs));
    push_bytes(l2~, " degraded="); push_u64(l2~, s.f1_degraded_glyphs);
    let _ = io.println(l2.as_slice());

    var l3: Vec<u8> = Vec.new();
    push_bytes(l3~, "  frame2_occluded_click: rejected="); push_u64(l3~, s.occluded_clicks_rejected);
    push_bytes(l3~, " high_refresh_unchanged="); push_bytes(l3~, if s.f2_high_refresh_unchanged { "true" } else { "false" });
    push_bytes(l3~, " diff_vs_f1="); push_i64(l3~, s.f2_diff_vs_f1);
    let _ = io.println(l3.as_slice());

    var l4: Vec<u8> = Vec.new();
    push_bytes(l4~, "  frame3_unoccluded_click: high_refresh="); push_bytes(l4~, if s.f3_high_refresh_after { "120Hz" } else { "60Hz" });
    push_bytes(l4~, " diff_vs_f1="); push_i64(l4~, s.f3_diff_vs_f1);
    push_bytes(l4~, " pillar_intact="); push_rgb(l4~, s.f3_occluded_pillar_px);
    let _ = io.println(l4.as_slice());

    var l5: Vec<u8> = Vec.new();
    push_bytes(l5~, "  frame4_5_orbited_click: snap_seq="); push_u64(l5~, s.f4_pre_render_snapshot_seq);
    push_bytes(l5~, "->"); push_u64(l5~, s.f4_post_render_snapshot_seq);
    push_bytes(l5~, " click_snap="); push_u64(l5~, s.f4_click_snapshot_seq);
    push_bytes(l5~, " theme="); push_bytes(l5~, if s.f4_dark_theme_after { "dark" } else { "light" });
    push_bytes(l5~, " panel_bg="); push_rgb(l5~, s.f4_unoccluded_panel_px);
    push_bytes(l5~, " panel_clicks="); push_u64(l5~, s.panel_clicks_dispatched);
    let _ = io.println(l5.as_slice());

    var l6: Vec<u8> = Vec.new();
    push_bytes(l6~, "  lifecycle: submitted="); push_u64(l6~, s.submitted_frames);
    push_bytes(l6~, " completed="); push_u64(l6~, s.completed_frames);
    push_bytes(l6~, " reclaimed="); push_u64(l6~, s.reclaimed_slots);
    push_bytes(l6~, " in_flight="); push_i64(l6~, s.in_flight_at_shutdown);
    push_bytes(l6~, " host_submits="); push_u64(l6~, s.host_queue_submits);
    push_bytes(l6~, " zui_devs="); push_u64(l6~, s.zui_devices_created);
    push_bytes(l6~, " zui_subs="); push_u64(l6~, s.zui_queues_submitted);
    push_bytes(l6~, " destroy="); push_bytes(l6~, if s.destroy_status_destroyed { "Destroyed" } else { "NOT_DESTROYED" });
    let _ = io.println(l6.as_slice());
}

pub fn main() -> i32 {
    var out_dir: Vec<u8> = Vec.new();
    var shader_dir: Vec<u8> = Vec.new();
    let argc = env.arg_count();
    var i: i64 = 1;
    while i < argc {
        env.arg(i) match {
            Option.Some(a) => {
                let s = a.as_slice();
                if bytes_eq(s, "--out-dir") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(v) => { out_dir = v; }
                        Option.None() => {}
                    };
                } else if bytes_eq(s, "--shader-dir") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(v) => { shader_dir = v; }
                        Option.None() => {}
                    };
                }
            }
            Option.None() => {}
        };
        i += 1;
    }

    let sum = run_world_space_3d_panel_session(shader_dir.as_slice(), out_dir.as_slice());
    if !sum.ok {
        var err_l: Vec<u8> = Vec.new();
        push_bytes(err_l~, "FAIL World-Space 3D Panel error_stage=");
        push_i64(err_l~, i64(sum.error_stage));
        let _ = io.println(err_l.as_slice());
        return 100 + sum.error_stage;
    }
    print_summary(sum^);
    let rc = verify_world_session_summary(sum^);
    if rc != 0 {
        var err_a: Vec<u8> = Vec.new();
        push_bytes(err_a~, "FAIL World-Space 3D Panel assertion code=");
        push_i64(err_a~, i64(rc));
        let _ = io.println(err_a.as_slice());
        return 200 + rc;
    }
    if out_dir.len() > 0 {
        var out_l: Vec<u8> = Vec.new();
        push_bytes(out_l~, "  ppm_dir: ");
        push_bytes(out_l~, out_dir.as_slice());
        let _ = io.println(out_l.as_slice());
    }
    let _ = io.println("ZUI_W2_WORLD_SPACE_3D_PANEL_PASS");
    return 0;
}
