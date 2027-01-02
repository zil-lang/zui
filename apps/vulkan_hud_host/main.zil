// ZUI Workstream W2 Runnable Verifiable Binary (`apps/vulkan_hud_host`):
// Executes native Vulkan 1.3/1.4 modes on the active GPU/Lavapipe driver:
//   Mode 1: Standalone Device Batch Draw (scissor clip, premul alpha blend, prepared glyph atlas,
//           degraded missing glyph, cold pipeline creation vs steady-state cached frame)
//   Mode 2: Same-Device 3D Host Borrowed-Pass HUD (3D scene -> ZUI HUD -> foreground 3D marker
//           inside ONE open VkRenderPass and ONE vkQueueSubmit, 0 ZUI devices/submits/pass-ends)
//   Mode 3: Formal Interactive 3D Settings Panel HUD (`--interactive-hud`):
//           Host-owned `VulkanHostContext` + borrowed `ZuiVulkanRenderer` + ONE persistent
//           `zui_settings_panel.SettingsWorkbench` with real HUD-vs-3D-camera input routing split,
//           multi-frame Lavapipe GPU execution, slider drag, CJK IME edit, 125% HiDPI resize,
//           exact lease recycling, and clean `Destroyed` teardown.
//
// CLI:
//   --out-batch-ppm <path>  Export Mode 1 real GPU readback image as P6 PPM
//   --out-hud-ppm <path>    Export Mode 2 real GPU readback image as P6 PPM
//   --interactive-hud       Run Mode 3 Formal Interactive 3D Settings Panel HUD (4 live frames)
//   --out-dir <dir>         Export Mode 3 Frame 1..4 PPM snapshots into <dir>
//   --shader-dir <path>     Override directory containing compiled *.spv binaries

import std.env as env;
import std.io as io;
import std.string as string;
import zui_abi;
import zui_2d;
import zui_gfx;
import zui_host;
import zui_settings_panel as sp;
import zui_platform_linux as zpl;
import zui_vulkan_backend as zui_vk;
import vulkan_host_ctx as vctx;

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

// Formats microseconds as "<ms>.<3-digit frac> ms (<us> us)" without floating-point libc formatting.
fn push_us_as_ms(out: Vec<u8>~, us: u64) {
    let whole = us / 1000u64;
    let frac = us % 1000u64;
    push_u64(out, whole);
    out.push(46u8); // '.'
    if frac < 100u64 { out.push(48u8); }
    if frac < 10u64 { out.push(48u8); }
    push_u64(out, frac);
    push_bytes(out, " ms (");
    push_u64(out, us);
    push_bytes(out, " us)");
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

fn println_kv_str(k: [u8]^, v: [u8]^) {
    var line: Vec<u8> = Vec.new();
    push_bytes(line~, k);
    push_bytes(line~, v);
    let _ = io.println(line.as_slice());
}

fn println_kv_u64(k: [u8]^, v: u64) {
    var line: Vec<u8> = Vec.new();
    push_bytes(line~, k);
    push_u64(line~, v);
    let _ = io.println(line.as_slice());
}

fn println_kv_us(k: [u8]^, us: u64) {
    var line: Vec<u8> = Vec.new();
    push_bytes(line~, k);
    push_us_as_ms(line~, us);
    let _ = io.println(line.as_slice());
}

// ============================================================================
// Mode 1 & Mode 2 Reporting & Execution (Preserved 100% Intact)
// ============================================================================

fn print_common_summary(label: [u8]^, res: zui_vk.GpuRenderResult^) {
    let _ = io.println(label);
    var api_line: Vec<u8> = Vec.new();
    push_bytes(api_line~, "  backend: Vulkan ");
    push_u64(api_line~, u64(zui_vk.vk_api_major(res.adapter.api_version)));
    push_bytes(api_line~, ".");
    push_u64(api_line~, u64(zui_vk.vk_api_minor(res.adapter.api_version)));
    push_bytes(api_line~, ".");
    push_u64(api_line~, u64(zui_vk.vk_api_patch(res.adapter.api_version)));
    let _ = io.println(api_line.as_slice());

    println_kv_str("  adapter: ", res.adapter.device_name.as_slice());
    println_kv_str("  execution_tier: ", res.adapter.execution_tier_label());
    println_kv_str("  target_format: ", zui_vk.vk_format_label(res.target_format));
    println_kv_str("  glyph_rasterizer: ", if res.freetype_active { "FreeType 2 (real outline atlas)" } else { "procedural fallback" });
    println_kv_us("  cold_pipeline_create: ", res.cold_pipeline_create_us);
    println_kv_us("  frame1_cold_total: ", res.cold_frame_total_us);
    println_kv_us("  frame2_steady_total: ", res.steady_frame_total_us);

    var stats: Vec<u8> = Vec.new();
    push_bytes(stats~, "  pipelines_created=");
    push_u64(stats~, res.pipelines_created);
    push_bytes(stats~, " pipeline_cache_hits=");
    push_u64(stats~, res.pipeline_cache_hits);
    push_bytes(stats~, " batches_recorded=");
    push_u64(stats~, res.batches_recorded);
    push_bytes(stats~, " instances_drawn=");
    push_u64(stats~, res.instances_drawn);
    let _ = io.println(stats.as_slice());

    var uploads: Vec<u8> = Vec.new();
    push_bytes(uploads~, "  prepass_uploads=");
    push_u64(uploads~, res.prepass_uploads);
    push_bytes(uploads~, " in_pass_uploads=");
    push_u64(uploads~, res.in_pass_uploads);
    push_bytes(uploads~, " degraded_missing_glyphs=");
    push_u64(uploads~, res.degraded_missing_glyphs);
    let _ = io.println(uploads.as_slice());

    var auth: Vec<u8> = Vec.new();
    push_bytes(auth~, "  zui_devices_created=");
    push_u64(auth~, res.zui_devices_created);
    push_bytes(auth~, " zui_queues_submitted=");
    push_u64(auth~, res.zui_queues_submitted);
    push_bytes(auth~, " zui_render_passes_ended=");
    push_u64(auth~, res.zui_render_passes_ended);
    push_bytes(auth~, " host_queue_submits=");
    push_u64(auth~, res.host_queue_submits);
    let _ = io.println(auth.as_slice());

    var tickets_line: Vec<u8> = Vec.new();
    push_bytes(tickets_line~, "  tickets: submitted=");
    push_u64(tickets_line~, res.submitted_frames);
    push_bytes(tickets_line~, " completed=");
    push_u64(tickets_line~, res.completed_frames);
    push_bytes(tickets_line~, " reclaimed=");
    push_u64(tickets_line~, res.reclaimed_slots);
    push_bytes(tickets_line~, " gfx_completed=");
    push_u64(tickets_line~, res.gfx_completed_tickets);
    push_bytes(tickets_line~, " gfx_active_slots=");
    push_i64(tickets_line~, res.gfx_active_slots);
    let _ = io.println(tickets_line.as_slice());
}

pub fn run_all_modes(shader_dir: [u8]^, out_batch_ppm: [u8]^, out_hud_ppm: [u8]^) -> i32 {
    let _ = io.println("=== ZUI W2 Native Vulkan 1.3 Batch Draw & Borrowed-Pass 3D Host HUD ===");

    // --- Mode 1: Standalone Device Batch Draw ---
    let res1 = zui_vk.run_standalone_batch_draw(shader_dir, 480u32, 320u32);
    if !res1.ok {
        println_kv_u64("FAIL Mode 1 Vulkan error_stage=", u64(res1.error_stage));
        return 10 + res1.error_stage;
    }
    print_common_summary("[Mode 1: Standalone Native Vulkan Device Batch Draw (480x320)]", res1^);
    let rc1 = zui_vk.verify_mode1_batch_result(res1^);
    var px1: Vec<u8> = Vec.new();
    push_bytes(px1~, "  pixels: bg(8,8)="); push_rgb(px1~, zui_vk.sample_pixel(res1^, 8u32, 8u32));
    push_bytes(px1~, " clip_out(24,24)="); push_rgb(px1~, zui_vk.sample_pixel(res1^, 24u32, 24u32));
    push_bytes(px1~, " clip_in(100,90)="); push_rgb(px1~, zui_vk.sample_pixel(res1^, 100u32, 90u32));
    push_bytes(px1~, " teal(235,60)="); push_rgb(px1~, zui_vk.sample_pixel(res1^, 235u32, 60u32));
    push_bytes(px1~, " blend_50pct(320,115)="); push_rgb(px1~, zui_vk.sample_pixel(res1^, 320u32, 115u32));
    let _ = io.println(px1.as_slice());
    if rc1 != 0 {
        println_kv_u64("FAIL Mode 1 pixel/lifecycle assertion code=", u64(rc1));
        return 40 + rc1;
    }
    let _ = io.println("  mode1_assertions: PASS (bg untouched, scissor clip exact, premul 50% blend exact, glyph atlas rendered, missing glyph degraded)");

    if out_batch_ppm.len() > 0 {
        if !zui_vk.write_result_ppm(res1^, out_batch_ppm) {
            let _ = io.println("FAIL: Could not write Mode 1 PPM output");
            return 80;
        }
        println_kv_str("  batch_ppm_written: ", out_batch_ppm);
    }

    // --- Mode 2: Same-Device 3D Host Borrowed-Pass HUD ---
    let res2 = zui_vk.run_borrowed_pass_3d_hud(shader_dir, 480u32, 320u32);
    if !res2.ok {
        println_kv_u64("FAIL Mode 2 Vulkan error_stage=", u64(res2.error_stage));
        return 20 + res2.error_stage;
    }
    print_common_summary("[Mode 2: Same-Device 3D Host Borrowed-Pass HUD (480x320)]", res2^);
    let rc2 = zui_vk.verify_mode2_hud_result(res2^);
    var px2: Vec<u8> = Vec.new();
    push_bytes(px2~, "  pixels: sky(460,12)="); push_rgb(px2~, zui_vk.sample_pixel(res2^, 460u32, 12u32));
    push_bytes(px2~, " 3d_prism(240,210)="); push_rgb(px2~, zui_vk.sample_pixel(res2^, 240u32, 210u32));
    push_bytes(px2~, " hud_over_3d(240,98)="); push_rgb(px2~, zui_vk.sample_pixel(res2^, 240u32, 98u32));
    push_bytes(px2~, " bar_in(100,126)="); push_rgb(px2~, zui_vk.sample_pixel(res2^, 100u32, 126u32));
    push_bytes(px2~, " bar_out(250,126)="); push_rgb(px2~, zui_vk.sample_pixel(res2^, 250u32, 126u32));
    push_bytes(px2~, " fg_3d_gold(389,259)="); push_rgb(px2~, zui_vk.sample_pixel(res2^, 389u32, 259u32));
    let _ = io.println(px2.as_slice());
    if rc2 != 0 {
        println_kv_u64("FAIL Mode 2 pixel/lifecycle assertion code=", u64(rc2));
        return 60 + rc2;
    }
    let _ = io.println("  mode2_assertions: PASS (3D scene preserved, translucent HUD blends over 3D, HUD clip & glyphs rendered, post-HUD 3D gold marker intact, single pass & single host submit)");

    if out_hud_ppm.len() > 0 {
        if !zui_vk.write_result_ppm(res2^, out_hud_ppm) {
            let _ = io.println("FAIL: Could not write Mode 2 PPM output");
            return 81;
        }
        println_kv_str("  hud_ppm_written: ", out_hud_ppm);
    }

    let _ = io.println("ZUI_W2_VULKAN_GPU_AND_3D_HUD_PASS");
    return 0;
}

// ============================================================================
// Mode 3: Formal Interactive 3D Settings Panel HUD (`Interactive3DHudSession`)
//   - Host-owned `VulkanHostContext` (VkDevice/VkQueue/VkRenderPass)
//   - Borrowed `ZuiVulkanRenderer` (0 VkDevices, 0 swapchains, 0 queues!)
//   - ONE persistent `zui_settings_panel.SettingsWorkbench` mounted once
//   - Real input routing split: inside HUD -> SettingsWorkbench; outside HUD -> 3D Camera
// ============================================================================

pub enum InputRouteTarget {
    HudConsumed,
    Host3DCamera,
    Ignored,
}

pub fn input_route_target_eq(a: InputRouteTarget, b: InputRouteTarget) -> bool {
    let ta = a match {
        InputRouteTarget.HudConsumed => 1u32,
        InputRouteTarget.Host3DCamera => 2u32,
        InputRouteTarget.Ignored => 3u32,
    };
    let tb = b match {
        InputRouteTarget.HudConsumed => 1u32,
        InputRouteTarget.Host3DCamera => 2u32,
        InputRouteTarget.Ignored => 3u32,
    };
    return ta == tb;
}

pub struct PointerRouteResult {
    pub target: InputRouteTarget,
    pub hud_action: sp.SettingsActionResult,
    pub camera_changed: bool,
}

pub struct InteractiveFrameReport {
    pub ok: bool,
    pub error_stage: i32,
    pub wait_outcome: vctx.HostWaitOutcome,
    pub frame_index: u64,
    pub phys_width: u32,
    pub phys_height: u32,
    pub target_format: u32,
    pub target_encoding: zui_vk.TargetColorEncoding,
    pub channel_order: zui_vk.TargetChannelOrder,
    pub dpi_scale: f64,
    pub batches_recorded: u64,
    pub instances_drawn: u64,
    pub prepass_uploads_this_frame: u64,
    pub in_pass_uploads: u64,
    pub degraded_missing_glyphs: u64,
    pub gpu_ready_glyphs: u32,
    pub frame_time_us: u64,
    pub raw_pixels: Vec<u8>,
    pub rgba_pixels: Vec<u8>,
}

impl InteractiveFrameReport {
    pub fn failed_with_outcome(stage: i32, outcome: vctx.HostWaitOutcome) -> InteractiveFrameReport {
        return InteractiveFrameReport {
            ok: false,
            error_stage: stage,
            wait_outcome: outcome,
            frame_index: 0u64,
            phys_width: 0u32,
            phys_height: 0u32,
            target_format: zui_vk.vk_format_r8g8b8a8_srgb(),
            target_encoding: zui_vk.TargetColorEncoding.Srgb8,
            channel_order: zui_vk.TargetChannelOrder.Rgba,
            dpi_scale: 1.0,
            batches_recorded: 0u64,
            instances_drawn: 0u64,
            prepass_uploads_this_frame: 0u64,
            in_pass_uploads: 0u64,
            degraded_missing_glyphs: 0u64,
            gpu_ready_glyphs: 0u32,
            frame_time_us: 0u64,
            raw_pixels: Vec.new(),
            rgba_pixels: Vec.new(),
        };
    }

    pub fn failed(stage: i32) -> InteractiveFrameReport {
        return InteractiveFrameReport.failed_with_outcome(stage, vctx.HostWaitOutcome.NotSubmitted);
    }
}

// Reclaims a single unsubmitted Pending ticket from `zui_gfx.DeviceState` on any pre-submit or
// vkQueueSubmit failure, keeping active ticket slots at 0 without disturbing unrelated Submitted work.
pub fn discard_pending_gfx_ticket(dev: zui_gfx.DeviceState~, ticket_id: u64) -> bool {
    let low = ticket_id & 0xFFFFu64;
    if low == 0u64 {
        return false;
    }
    let slot_idx = i64(low - 1u64);
    let req_gen = ticket_id >> 16u64;
    if slot_idx < 0 || slot_idx >= dev.ticket_slots.len() {
        return false;
    }
    let slot_copy = dev.ticket_slots.as_slice()[slot_idx];
    if !slot_copy.occupied
        || slot_copy.slot_gen != req_gen
        || slot_copy.ticket.ticket_id != ticket_id
    {
        return false;
    }
    if !zui_gfx.ticket_state_eq(slot_copy.ticket.state, zui_gfx.TicketState.Pending) {
        return false;
    }
    var discarded_t = slot_copy.ticket;
    discarded_t.state = zui_gfx.TicketState.Discarded;
    let slots = dev.ticket_slots.as_mut_slice();
    slots[slot_idx].occupied = false;
    slots[slot_idx].slot_gen += 1u64;
    dev.free_slots.push(slot_idx);
    let cap = zui_gfx.recent_completed_capacity();
    if dev.recent_retired.len() < cap {
        dev.recent_retired.push(discarded_t);
    } else {
        let ridx = dev.recent_retired_head;
        let rs = dev.recent_retired.as_mut_slice();
        rs[ridx] = discarded_t;
        dev.recent_retired_head = (ridx + 1) % cap;
    }
    dev.total_discarded_tickets += 1u64;
    return true;
}

pub struct Interactive3DHudSession {
    pub initialized: bool,
    pub host: vctx.VulkanHostContext,
    pub zui: zui_vk.ZuiVulkanRenderer,
    pub workbench: sp.SettingsWorkbench,
    pub dev_state: zui_gfx.DeviceState,
    pub root_id: zui_abi.RootId,
    pub surface_id: zui_abi.SurfaceId,
    pub device_id: zui_abi.DeviceId,

    pub logical_width: f64,
    pub logical_height: f64,
    pub dpi_scale: f64,
    pub env_rev: u64,
    pub hud_rect: zui_abi.RectF,

    pub camera_yaw: f64,
    pub camera_pitch: f64,
    pub camera_dragging: bool,
    pub camera_drag_last_x: f64,
    pub camera_drag_last_y: f64,
    pub hud_pointer_captured: bool,

    pub hud_events_routed: u64,
    pub host_camera_events_routed: u64,
    pub frames_rendered: u64,
    pub next_pointer_seq: u64,
    pub next_timestamp_ns: u64,
    pub freetype_active: bool,
    pub has_unconfirmed_frame: bool,
    pub unconfirmed_ticket_id: u64,
    pub unconfirmed_lease: zui_vk.GpuFrameLease,
}

impl Interactive3DHudSession {
    pub fn create(
        shader_dir: [u8]^,
        logical_w: f64,
        logical_h: f64,
        hud_rect: zui_abi.RectF
    ) -> Interactive3DHudSession {
        return Interactive3DHudSession.create_with_format(
            shader_dir,
            logical_w,
            logical_h,
            hud_rect,
            zui_vk.vk_format_r8g8b8a8_srgb()
        );
    }

    pub fn create_with_format(
        shader_dir: [u8]^,
        logical_w: f64,
        logical_h: f64,
        hud_rect: zui_abi.RectF,
        color_format: u32
    ) -> Interactive3DHudSession {
        let phys_w = u32(zui_abi.f64_round(logical_w));
        let phys_h = u32(zui_abi.f64_round(logical_h));
        var host = vctx.VulkanHostContext.create_with_format(phys_w, phys_h, shader_dir, color_format);
        let root_id = zui_abi.RootId.new(30u64, 1u64);
        let surf_id = zui_abi.SurfaceId.new(30u64, 1u64);
        let dev_id = zui_abi.DeviceId.new(1u64, 1u64);
        var dev_state = zui_gfx.DeviceState.new(dev_id);
        dev_state.attach_surface(surf_id);

        var fonts = zpl.create_linux_font_registry();
        let ft_active = fonts.has_freetype();
        var wb = sp.SettingsWorkbench.new_with_fonts(root_id, fonts);

        if !host.ready {
            let empty_zui = zui_vk.ZuiVulkanRenderer.init_borrowed(
                c_null(), c_null(), zui_vk.VkMemoryPropsRaw.zero(), 0u64,
                color_format, shader_dir
            );
            return Interactive3DHudSession {
                initialized: false,
                host: host,
                zui: empty_zui,
                workbench: wb,
                dev_state: dev_state,
                root_id: root_id,
                surface_id: surf_id,
                device_id: dev_id,
                logical_width: logical_w,
                logical_height: logical_h,
                dpi_scale: 1.0,
                env_rev: 1u64,
                hud_rect: hud_rect,
                camera_yaw: 0.0,
                camera_pitch: 0.0,
                camera_dragging: false,
                camera_drag_last_x: 0.0,
                camera_drag_last_y: 0.0,
                hud_pointer_captured: false,
                hud_events_routed: 0u64,
                host_camera_events_routed: 0u64,
                frames_rendered: 0u64,
                next_pointer_seq: 1u64,
                next_timestamp_ns: 1000u64,
                freetype_active: ft_active,
                has_unconfirmed_frame: false,
                unconfirmed_ticket_id: 0u64,
                unconfirmed_lease: zui_vk.GpuFrameLease.empty(),
            };
        }

        let zui = host.create_borrowed_zui_renderer(shader_dir);
        let ok = host.ready && zui.initialized;
        return Interactive3DHudSession {
            initialized: ok,
            host: host,
            zui: zui,
            workbench: wb,
            dev_state: dev_state,
            root_id: root_id,
            surface_id: surf_id,
            device_id: dev_id,
            logical_width: logical_w,
            logical_height: logical_h,
            dpi_scale: 1.0,
            env_rev: 1u64,
            hud_rect: hud_rect,
            camera_yaw: 0.0,
            camera_pitch: 0.0,
            camera_dragging: false,
            camera_drag_last_x: 0.0,
            camera_drag_last_y: 0.0,
            hud_pointer_captured: false,
            hud_events_routed: 0u64,
            host_camera_events_routed: 0u64,
            frames_rendered: 0u64,
            next_pointer_seq: 1u64,
            next_timestamp_ns: 1000u64,
            freetype_active: ft_active,
            has_unconfirmed_frame: false,
            unconfirmed_ticket_id: 0u64,
            unconfirmed_lease: zui_vk.GpuFrameLease.empty(),
        };
    }

    pub fn current_layout_env(self^) -> zui_abi.LayoutEnv {
        var le = zui_abi.LayoutEnv.desktop(self.hud_rect.w, self.hud_rect.h, self.dpi_scale, self.env_rev);
        le.viewport = self.hud_rect;
        return le;
    }

    // Real host-level input routing split:
    //   - Pointer events hitting inside `self.hud_rect` (or captured by HUD) route to `SettingsWorkbench`
    //     and are CONSUMED so the 3D host camera NEVER rotates or pans when interacting with UI!
    //   - Pointer events outside `self.hud_rect` route to the 3D host camera controller and NEVER
    //     mutate `SettingsWorkbench`!
    pub fn route_pointer_event(self~, pe: zui_abi.PointerEvent) -> PointerRouteResult {
        let env = self.current_layout_env();
        let is_down = pe.phase match { zui_abi.PointerPhase.Down => true, _ => false };
        let is_move = pe.phase match { zui_abi.PointerPhase.Move => true, _ => false };
        let is_up = pe.phase match { zui_abi.PointerPhase.Up => true, _ => false };
        let is_cancel = pe.phase match { zui_abi.PointerPhase.Cancel => true, _ => false };
        let in_hud = self.hud_rect.contains(pe.pos);

        if is_down {
            if in_hud {
                self.hud_pointer_captured = true;
                self.camera_dragging = false;
                self.hud_events_routed += 1u64;
                let act = self.workbench.handle_pointer_event(pe, env^);
                return PointerRouteResult {
                    target: InputRouteTarget.HudConsumed,
                    hud_action: act,
                    camera_changed: false,
                };
            }
            self.hud_pointer_captured = false;
            self.camera_dragging = true;
            self.camera_drag_last_x = pe.pos.x;
            self.camera_drag_last_y = pe.pos.y;
            self.host_camera_events_routed += 1u64;
            return PointerRouteResult {
                target: InputRouteTarget.Host3DCamera,
                hud_action: sp.SettingsActionResult.none(),
                camera_changed: false,
            };
        }

        if is_move {
            if self.hud_pointer_captured {
                self.hud_events_routed += 1u64;
                let act = self.workbench.handle_pointer_event(pe, env^);
                return PointerRouteResult {
                    target: InputRouteTarget.HudConsumed,
                    hud_action: act,
                    camera_changed: false,
                };
            }
            if self.camera_dragging {
                let dx = pe.pos.x - self.camera_drag_last_x;
                let dy = pe.pos.y - self.camera_drag_last_y;
                self.camera_drag_last_x = pe.pos.x;
                self.camera_drag_last_y = pe.pos.y;
                self.camera_yaw += dx * 0.008;
                self.camera_pitch = zui_abi.f64_clamp(self.camera_pitch + dy * 0.006, -0.75, 0.75);
                self.host_camera_events_routed += 1u64;
                return PointerRouteResult {
                    target: InputRouteTarget.Host3DCamera,
                    hud_action: sp.SettingsActionResult.none(),
                    camera_changed: zui_abi.f64_abs(dx) > 1.0e-6 || zui_abi.f64_abs(dy) > 1.0e-6,
                };
            }
            if in_hud {
                self.hud_events_routed += 1u64;
                let act = self.workbench.handle_pointer_event(pe, env^);
                return PointerRouteResult {
                    target: InputRouteTarget.HudConsumed,
                    hud_action: act,
                    camera_changed: false,
                };
            }
            return PointerRouteResult {
                target: InputRouteTarget.Ignored,
                hud_action: sp.SettingsActionResult.none(),
                camera_changed: false,
            };
        }

        if is_up || is_cancel {
            if self.hud_pointer_captured {
                self.hud_pointer_captured = false;
                self.hud_events_routed += 1u64;
                let act = self.workbench.handle_pointer_event(pe, env^);
                return PointerRouteResult {
                    target: InputRouteTarget.HudConsumed,
                    hud_action: act,
                    camera_changed: false,
                };
            }
            if self.camera_dragging {
                var changed = false;
                if is_up {
                    let dx = pe.pos.x - self.camera_drag_last_x;
                    let dy = pe.pos.y - self.camera_drag_last_y;
                    if zui_abi.f64_abs(dx) > 1.0e-6 || zui_abi.f64_abs(dy) > 1.0e-6 {
                        self.camera_yaw += dx * 0.008;
                        self.camera_pitch = zui_abi.f64_clamp(self.camera_pitch + dy * 0.006, -0.75, 0.75);
                        changed = true;
                    }
                }
                self.camera_dragging = false;
                self.host_camera_events_routed += 1u64;
                return PointerRouteResult {
                    target: InputRouteTarget.Host3DCamera,
                    hud_action: sp.SettingsActionResult.none(),
                    camera_changed: changed,
                };
            }
        }

        return PointerRouteResult {
            target: InputRouteTarget.Ignored,
            hud_action: sp.SettingsActionResult.none(),
            camera_changed: false,
        };
    }

    pub fn click_hud_node_center(self~, node_id: u64) -> PointerRouteResult {
        let env = self.current_layout_env();
        if self.workbench.pending_layout {
            let _ = self.workbench.sync_state(env^, true);
        }
        let idx = self.workbench.tree.find_index_by_node_id(node_id);
        if idx < 0 {
            return PointerRouteResult {
                target: InputRouteTarget.Ignored,
                hud_action: sp.SettingsActionResult.none(),
                camera_changed: false,
            };
        }
        let r = self.workbench.tree.nodes.as_slice()[idx].rect;
        let pt = zui_abi.PointF.new(r.x + r.w * 0.5, r.y + r.h * 0.5);
        let seq = self.next_pointer_seq;
        self.next_pointer_seq += 1u64;
        let ts = self.next_timestamp_ns;
        self.next_timestamp_ns += 50u64;
        let _ = self.route_pointer_event(
            zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, pt, self.env_rev, seq, ts, 1u32)
        );
        return self.route_pointer_event(
            zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, pt, self.env_rev, seq, ts + 20u64, 0u32)
        );
    }

    pub fn drag_slider_via_pointer(self~, dx_start: f64, dx_mid: f64, dx_end: f64) -> PointerRouteResult {
        let env = self.current_layout_env();
        if self.workbench.pending_layout {
            let _ = self.workbench.sync_state(env^, true);
        }
        let idx = self.workbench.tree.find_index_by_node_id(self.workbench.slider_track_node_id);
        if idx < 0 {
            return PointerRouteResult {
                target: InputRouteTarget.Ignored,
                hud_action: sp.SettingsActionResult.none(),
                camera_changed: false,
            };
        }
        let tr = self.workbench.tree.nodes.as_slice()[idx].rect;
        let cy = tr.y + tr.h * 0.5;
        let seq = self.next_pointer_seq;
        self.next_pointer_seq += 1u64;
        let ts = self.next_timestamp_ns;
        self.next_timestamp_ns += 80u64;
        let _ = self.route_pointer_event(
            zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, zui_abi.PointF.new(tr.x + dx_start, cy), self.env_rev, seq, ts, 1u32)
        );
        let _ = self.route_pointer_event(
            zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Move, zui_abi.PointF.new(tr.x + dx_mid, cy), self.env_rev, seq, ts + 20u64, 1u32)
        );
        let _ = self.route_pointer_event(
            zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Move, zui_abi.PointF.new(tr.x + dx_end, cy), self.env_rev, seq, ts + 40u64, 1u32)
        );
        return self.route_pointer_event(
            zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, zui_abi.PointF.new(tr.x + dx_end, cy), self.env_rev, seq, ts + 60u64, 0u32)
        );
    }

    pub fn edit_display_name_cjk(self~, preedit_utf8: [u8]^, commit_utf8: [u8]^) -> bool {
        let click_res = self.click_hud_node_center(self.workbench.display_name_input_node_id);
        if !input_route_target_eq(click_res.target, InputRouteTarget.HudConsumed) {
            return false;
        }
        let env = self.current_layout_env();
        let sid = if self.workbench.text_session.active
            && self.workbench.ime_focused_node_id == self.workbench.display_name_input_node_id
        {
            self.workbench.text_session.session
        } else {
            self.workbench.focus_node_with_ime(self.workbench.display_name_input_node_id, env^)
        };
        if !sid.is_valid() {
            return false;
        }
        let st_pre = self.workbench.on_preedit_update(sid, 1u64, preedit_utf8, preedit_utf8.len(), env^);
        let pre_ok = st_pre match { zui_host.EditStatus.Accepted => true, _ => false };
        if !pre_ok {
            return false;
        }
        let st_com = self.workbench.on_commit(sid, 2u64, commit_utf8, env^);
        let com_ok = st_com match { zui_host.EditStatus.Accepted => true, _ => false };
        return com_ok;
    }

    pub fn drag_3d_camera_outside_hud(
        self~,
        x0: f64, y0: f64,
        x1: f64, y1: f64,
        x2: f64, y2: f64
    ) -> PointerRouteResult {
        let seq = self.next_pointer_seq;
        self.next_pointer_seq += 1u64;
        let ts = self.next_timestamp_ns;
        self.next_timestamp_ns += 80u64;
        let _ = self.route_pointer_event(
            zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Down, zui_abi.PointF.new(x0, y0), self.env_rev, seq, ts, 1u32)
        );
        let r1 = self.route_pointer_event(
            zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Move, zui_abi.PointF.new(x1, y1), self.env_rev, seq, ts + 20u64, 1u32)
        );
        let r2 = self.route_pointer_event(
            zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Move, zui_abi.PointF.new(x2, y2), self.env_rev, seq, ts + 40u64, 1u32)
        );
        var r_up = self.route_pointer_event(
            zui_abi.PointerEvent.mouse(zui_abi.PointerPhase.Up, zui_abi.PointF.new(x2, y2), self.env_rev, seq, ts + 60u64, 0u32)
        );
        if r1.camera_changed || r2.camera_changed {
            r_up.camera_changed = true;
        }
        return r_up;
    }

    // Single shared settlement helper for an in-flight submitted frame whose completion
    // wait has not yet been confirmed:
    //   - FenceSignaled / DeviceIdleConfirmed -> safely completes ZUI lease & zui_gfx ticket,
    //     increments frames_rendered, and clears unconfirmed tracking.
    //   - DeviceLost -> marks host device_lost, notifies ZUI & retires zui_gfx ticket as DeviceLost,
    //     and clears unconfirmed tracking.
    //   - UnconfirmedWaitFailed -> keeps unconfirmed_ticket_id & unconfirmed_lease intact so neither
    //     command buffer reuse, new ticket issue, nor GPU handle destruction can happen prematurely.
    pub fn settle_unconfirmed_frame(self~) -> vctx.HostWaitOutcome {
        if !self.has_unconfirmed_frame {
            return vctx.HostWaitOutcome.FenceSignaled;
        }
        if self.host.device_lost {
            self.zui.mark_device_wait_failed();
            let _ = self.dev_state.on_device_lost(self.device_id);
            self.has_unconfirmed_frame = false;
            self.unconfirmed_ticket_id = 0u64;
            self.unconfirmed_lease = zui_vk.GpuFrameLease.empty();
            return vctx.HostWaitOutcome.DeviceLost;
        }
        let wait_res = self.host.wait_submitted_frame();
        return wait_res match {
            vctx.HostWaitOutcome.FenceSignaled => {
                if self.unconfirmed_lease.is_valid() {
                    let _ = self.zui.on_host_fence_completed(self.unconfirmed_lease);
                }
                if self.unconfirmed_ticket_id != 0u64 {
                    let _ = self.dev_state.complete_ticket(self.unconfirmed_ticket_id);
                }
                self.frames_rendered += 1u64;
                self.has_unconfirmed_frame = false;
                self.unconfirmed_ticket_id = 0u64;
                self.unconfirmed_lease = zui_vk.GpuFrameLease.empty();
                vctx.HostWaitOutcome.FenceSignaled
            }
            vctx.HostWaitOutcome.DeviceIdleConfirmed => {
                if self.unconfirmed_lease.is_valid() {
                    let _ = self.zui.on_host_fence_completed(self.unconfirmed_lease);
                }
                if self.unconfirmed_ticket_id != 0u64 {
                    let _ = self.dev_state.complete_ticket(self.unconfirmed_ticket_id);
                }
                self.frames_rendered += 1u64;
                self.has_unconfirmed_frame = false;
                self.unconfirmed_ticket_id = 0u64;
                self.unconfirmed_lease = zui_vk.GpuFrameLease.empty();
                vctx.HostWaitOutcome.DeviceIdleConfirmed
            }
            vctx.HostWaitOutcome.DeviceLost => {
                self.host.device_lost = true;
                self.zui.mark_device_wait_failed();
                let _ = self.dev_state.on_device_lost(self.device_id);
                self.has_unconfirmed_frame = false;
                self.unconfirmed_ticket_id = 0u64;
                self.unconfirmed_lease = zui_vk.GpuFrameLease.empty();
                vctx.HostWaitOutcome.DeviceLost
            }
            vctx.HostWaitOutcome.UnconfirmedWaitFailed => {
                self.zui.mark_device_wait_failed();
                vctx.HostWaitOutcome.UnconfirmedWaitFailed
            }
            vctx.HostWaitOutcome.NotSubmitted => {
                self.zui.mark_device_wait_failed();
                vctx.HostWaitOutcome.UnconfirmedWaitFailed
            }
        };
    }

    // Resizes the host's offscreen physical target for a new DPI scale (e.g. 1.0 -> 1.25)
    // while keeping the SAME VkDevice, SAME VkRenderPass, SAME ZuiVulkanRenderer, and SAME SettingsWorkbench!
    pub fn set_dpi_scale_and_resize(self~, new_scale: f64) -> bool {
        if !self.initialized || self.host.device_lost || self.zui.destroy_deferred || new_scale <= 0.0 {
            return false;
        }
        if self.has_unconfirmed_frame {
            let prev_wait = self.settle_unconfirmed_frame();
            let settled = vctx.host_wait_outcome_eq(prev_wait, vctx.HostWaitOutcome.FenceSignaled)
                || vctx.host_wait_outcome_eq(prev_wait, vctx.HostWaitOutcome.DeviceIdleConfirmed);
            if !settled {
                return false;
            }
        }
        let new_w = u32(zui_abi.f64_round(self.logical_width * new_scale));
        let new_h = u32(zui_abi.f64_round(self.logical_height * new_scale));
        if !self.host.resize_target(new_w, new_h) {
            return false;
        }
        self.dpi_scale = new_scale;
        self.env_rev += 1u64;
        self.workbench.pending_layout = true;
        self.workbench.dirty_paint = true;
        return true;
    }

    // Renders ONE complete live frame on the SAME VkDevice & SAME VkRenderPass:
    //   0. Guard single command buffer & ticket ownership: settle any prior unconfirmed submission
    //      BEFORE issuing any new GFX ticket or calling begin_frame_cmd / vkResetCommandBuffer!
    //   1. Persistent `SettingsWorkbench.build_draw_list(env)` (shared HiDPI glyph demand preparation)
    //   2. `ZuiVulkanRenderer.prepare_frame_before_pass` (pre-pass atlas upload OUTSIDE render pass)
    //   3. Host opens VkRenderPass & draws 3D background geometry driven by (camera_yaw, camera_pitch)
    //   4. ZUI borrows the SAME open VkRenderPass (`record_into_borrowed_render_pass`)
    //   5. Host draws foreground 3D gold marker AFTER ZUI returns in the SAME VkRenderPass
    //   6. Host ends pass, copies framebuffer for readback, calls vkQueueSubmit (1x), waits fence,
    //      calls `on_host_fence_completed(lease)` to commit atlas & reclaim slot!
    pub fn render_frame(self~) -> InteractiveFrameReport {
        if !self.initialized || self.host.device_lost {
            return InteractiveFrameReport.failed_with_outcome(
                1,
                if self.host.device_lost { vctx.HostWaitOutcome.DeviceLost } else { vctx.HostWaitOutcome.NotSubmitted }
            );
        }
        if self.zui.destroy_deferred || self.zui.destroyed_gpu_resources || self.host.destroyed_vulkan_handles {
            return InteractiveFrameReport.failed_with_outcome(1, vctx.HostWaitOutcome.NotSubmitted);
        }
        // Strictly block issuing new GFX tickets or resetting the single host command buffer
        // while a prior GPU submission has not been proven complete!
        if self.has_unconfirmed_frame {
            let prev_wait = self.settle_unconfirmed_frame();
            let prev_settled = vctx.host_wait_outcome_eq(prev_wait, vctx.HostWaitOutcome.FenceSignaled)
                || vctx.host_wait_outcome_eq(prev_wait, vctx.HostWaitOutcome.DeviceIdleConfirmed);
            if !prev_settled {
                return InteractiveFrameReport.failed_with_outcome(3, prev_wait);
            }
        }

        let t0_ns = zui_vk.monotonic_now_ns();
        let env = self.current_layout_env();

        // 1. Build DrawList from the SINGLE persistent SettingsWorkbench instance
        var dl = self.workbench.build_draw_list(env^);
        // Subtle cyan accent frame around the floating 3D HUD panel
        let hud_border = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(71u8, 199u8, 245u8, 230u8));
        dl.stroke_rect(self.hud_rect, zui_abi.CornerRadiiF.all(4.0), 1.5, hud_border);

        // 2. Plan & issue Pending ticket via zui_gfx (Lifecycle State 1: Pending / Unsubmitted)
        let vp_full = zui_abi.RectF.new(0.0, 0.0, self.logical_width, self.logical_height);
        let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
        let opts = zui_gfx.PrepareOptions.borrowed_hud(self.root_id, self.surface_id, self.device_id, vp_full, self.dpi_scale);
        let pf = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts);
        if !zui_gfx.prepared_status_eq(pf.status, zui_gfx.PreparedStatus.Ready) {
            return InteractiveFrameReport.failed(2);
        }
        let ticket_id = self.dev_state.begin_plan_ticket(pf.passes^, 1u64) match {
            .ok(t) => t.ticket_id,
            .err(_) => { return InteractiveFrameReport.failed(3); }
        };

        // 3. Begin host command buffer & run ZUI pre-pass atlas upload strictly OUTSIDE render pass.
        //    Any pre-submit failure MUST cancel/discard the Pending zui_gfx ticket so NO slots leak!
        if !self.host.begin_frame_cmd() {
            let _ = discard_pending_gfx_ticket(self.dev_state~, ticket_id);
            return InteractiveFrameReport.failed(4);
        }
        let prep = self.zui.prepare_frame_before_pass(
            self.host.cmd_buf_handle(),
            dl^,
            self.logical_width,
            self.logical_height,
            self.dpi_scale,
            ticket_id,
            true
        );
        if !prep.valid {
            let _ = discard_pending_gfx_ticket(self.dev_state~, ticket_id);
            return InteractiveFrameReport.failed(5);
        }

        // 4. Open ONE VkRenderPass: 3D sky color (linear light for sRGB target) gently responds to camera_yaw
        let yaw_mag = zui_abi.f64_min(1.0, zui_abi.f64_abs(self.camera_yaw));
        let sky_r = f32(zui_abi.srgb_channel_to_linear((14.0 + yaw_mag * 28.0) / 255.0));
        let sky_g = f32(zui_abi.srgb_channel_to_linear((22.0 + yaw_mag * 18.0) / 255.0));
        let sky_b = f32(zui_abi.srgb_channel_to_linear((44.0 + yaw_mag * 32.0) / 255.0));
        self.host.begin_render_pass(sky_r, sky_g, sky_b, 1.0f32);

        // 5. Host draws 3D background geometry BEFORE ZUI HUD
        self.host.draw_3d_background(self.camera_yaw, self.camera_pitch);

        // 6. ZUI records SettingsWorkbench HUD into the SAME open VkRenderPass
        let batches_before = self.zui.total_batches_recorded;
        let insts_before = self.zui.total_instances_drawn;
        if !self.zui.record_into_borrowed_render_pass(
            self.host.cmd_buf_handle(),
            self.host.width,
            self.host.height,
            prep^
        ) {
            let _ = self.zui.cancel_prepared_frame(prep.lease);
            let _ = discard_pending_gfx_ticket(self.dev_state~, ticket_id);
            return InteractiveFrameReport.failed(6);
        }

        // 7. Host draws foreground 3D gold marker AFTER ZUI HUD returns, in the SAME VkRenderPass!
        self.host.draw_3d_foreground_marker();

        // 8. End pass, copy framebuffer, and call vkQueueSubmit (1x).
        //    Do NOT transition either ZuiVulkanRenderer or zui_gfx.DeviceState to Submitted until
        //    vkQueueSubmit returns VK_SUCCESS!
        let submit_res = self.host.end_pass_copy_and_submit();
        let submit_ok = submit_res match {
            vctx.HostSubmitOutcome.Submitted => true,
            vctx.HostSubmitOutcome.DeviceLost => {
                let _ = self.zui.on_submit_failed(prep.lease);
                self.zui.mark_device_wait_failed();
                let _ = self.dev_state.on_device_lost(self.device_id);
                return InteractiveFrameReport.failed_with_outcome(7, vctx.HostWaitOutcome.DeviceLost);
            }
            vctx.HostSubmitOutcome.FailedUnsubmitted => {
                let _ = self.zui.on_submit_failed(prep.lease);
                let _ = discard_pending_gfx_ticket(self.dev_state~, ticket_id);
                return InteractiveFrameReport.failed_with_outcome(7, vctx.HostWaitOutcome.NotSubmitted);
            }
        };
        if !submit_ok {
            let _ = self.zui.on_submit_failed(prep.lease);
            let _ = discard_pending_gfx_ticket(self.dev_state~, ticket_id);
            return InteractiveFrameReport.failed(7);
        }

        // 9. Lifecycle State 2 (Submitted / InFlight): vkQueueSubmit returned VK_SUCCESS.
        let zui_submitted = self.zui.mark_frame_submitted(prep.lease);
        let gfx_submitted = if zui_submitted { self.dev_state.submit_ticket(ticket_id) } else { false };
        if !zui_submitted || !gfx_submitted {
            let fb_wait = self.host.wait_submitted_frame();
            if vctx.host_wait_outcome_eq(fb_wait, vctx.HostWaitOutcome.DeviceLost) {
                self.zui.mark_device_wait_failed();
                let _ = self.dev_state.on_device_lost(self.device_id);
                return InteractiveFrameReport.failed_with_outcome(8, vctx.HostWaitOutcome.DeviceLost);
            }
            if vctx.host_wait_outcome_eq(fb_wait, vctx.HostWaitOutcome.FenceSignaled)
                || vctx.host_wait_outcome_eq(fb_wait, vctx.HostWaitOutcome.DeviceIdleConfirmed)
            {
                if zui_submitted {
                    let _ = self.zui.on_host_fence_completed(prep.lease);
                } else {
                    let _ = self.zui.cancel_prepared_frame(prep.lease);
                }
                if gfx_submitted {
                    let _ = self.dev_state.complete_ticket(ticket_id);
                } else {
                    let _ = discard_pending_gfx_ticket(self.dev_state~, ticket_id);
                }
                return InteractiveFrameReport.failed_with_outcome(9, fb_wait);
            }
            self.zui.mark_device_wait_failed();
            self.has_unconfirmed_frame = true;
            self.unconfirmed_ticket_id = if gfx_submitted { ticket_id } else { 0u64 };
            self.unconfirmed_lease = if zui_submitted { prep.lease } else { zui_vk.GpuFrameLease.empty() };
            return InteractiveFrameReport.failed_with_outcome(8, vctx.HostWaitOutcome.UnconfirmedWaitFailed);
        }

        // 10. Record in-flight ownership & settle via the single shared `settle_unconfirmed_frame()`:
        //     - FenceSignaled / DeviceIdleConfirmed -> State 3 (Confirmed Completed):
        //         completes lease & gfx ticket, increments frames_rendered, clears unconfirmed tracking.
        //     - DeviceLost -> retires gfx state as DeviceLost without completing lease.
        //     - UnconfirmedWaitFailed -> keeps unconfirmed lease & ticket intact so future
        //         render_frame() / shutdown() calls MUST settle this submission first!
        self.has_unconfirmed_frame = true;
        self.unconfirmed_ticket_id = ticket_id;
        self.unconfirmed_lease = prep.lease;
        let wait_res = self.settle_unconfirmed_frame();
        let wait_ok = vctx.host_wait_outcome_eq(wait_res, vctx.HostWaitOutcome.FenceSignaled)
            || vctx.host_wait_outcome_eq(wait_res, vctx.HostWaitOutcome.DeviceIdleConfirmed);
        if !wait_ok {
            return InteractiveFrameReport.failed_with_outcome(8, wait_res);
        }

        let raw = self.host.readback_raw_pixels();
        let rgba = zui_vk.convert_rgba_to_display_srgb8_with_order(
            raw.as_slice(),
            self.host.width,
            self.host.height,
            self.host.color_encoding,
            self.host.channel_order
        );
        let t1_ns = zui_vk.monotonic_now_ns();

        return InteractiveFrameReport {
            ok: true,
            error_stage: 0,
            wait_outcome: wait_res,
            frame_index: self.frames_rendered,
            phys_width: self.host.width,
            phys_height: self.host.height,
            target_format: self.host.color_format,
            target_encoding: self.host.color_encoding,
            channel_order: self.host.channel_order,
            dpi_scale: self.dpi_scale,
            batches_recorded: self.zui.total_batches_recorded - batches_before,
            instances_drawn: self.zui.total_instances_drawn - insts_before,
            prepass_uploads_this_frame: prep.prepass_uploads_this_frame,
            in_pass_uploads: self.zui.in_pass_uploads_count,
            degraded_missing_glyphs: prep.degraded_missing_glyphs,
            gpu_ready_glyphs: prep.gpu_ready_glyphs,
            frame_time_us: if t1_ns >= t0_ns { (t1_ns - t0_ns) / 1000u64 } else { 0u64 },
            raw_pixels: raw,
            rgba_pixels: rgba,
        };
    }

    pub fn shutdown(self~) -> zui_vk.RendererDestroyStatus {
        // Explicit wait-checked teardown sharing `settle_unconfirmed_frame()` so ZERO
        // `Submitted` GFX tickets or active slots ever remain after any successful teardown:
        //   - Device lost -> dev_state.on_device_lost() + destroy_on_device_lost() -> DestroyedOnDeviceLost
        //   - Unconfirmed in-flight submission -> settle_unconfirmed_frame() FIRST:
        //       * FenceSignaled / DeviceIdleConfirmed -> completes BOTH ZUI lease & GFX ticket,
        //         then cleanly destroys ZUI & host handles.
        //       * DeviceLost -> routes to destroy_on_device_lost() (GFX ticket already DeviceLost).
        //       * UnconfirmedWaitFailed -> destroy_after_device_idle(false) -> BusyInFlightDeferred
        //         without freeing ZUI or host handles!
        var st = zui_vk.RendererDestroyStatus.AlreadyDestroyed;

        if self.host.device_lost {
            self.has_unconfirmed_frame = false;
            self.unconfirmed_ticket_id = 0u64;
            self.unconfirmed_lease = zui_vk.GpuFrameLease.empty();
            let _ = self.dev_state.on_device_lost(self.device_id);
            self.host.drain_device_for_device_lost_teardown();
            st = self.zui.destroy_on_device_lost();
            let _ = self.host.destroy();
            self.initialized = false;
            return st;
        }

        if self.has_unconfirmed_frame {
            let was_destroyed_before = self.zui.destroyed_gpu_resources;
            let settle_res = self.settle_unconfirmed_frame();
            if vctx.host_wait_outcome_eq(settle_res, vctx.HostWaitOutcome.DeviceLost) {
                self.host.drain_device_for_device_lost_teardown();
                st = self.zui.destroy_on_device_lost();
                let _ = self.host.destroy();
                self.initialized = false;
                return st;
            }
            let settled_ok = vctx.host_wait_outcome_eq(settle_res, vctx.HostWaitOutcome.FenceSignaled)
                || vctx.host_wait_outcome_eq(settle_res, vctx.HostWaitOutcome.DeviceIdleConfirmed);
            if !settled_ok {
                self.zui.mark_device_wait_failed();
                st = self.zui.destroy_after_device_idle(false);
                self.host.destroy_skipped_in_flight = true;
                return st;
            }
            // If an earlier deferred shutdown set `zui.destroy_deferred`, completing the final
            // in-flight lease inside `on_host_fence_completed()` auto-finalized ZUI GPU teardown.
            if !was_destroyed_before && self.zui.destroyed_gpu_resources {
                if !self.host.destroy() {
                    self.host.destroy_skipped_in_flight = true;
                    return zui_vk.RendererDestroyStatus.BusyInFlightDeferred;
                }
                self.initialized = false;
                return if vctx.host_wait_outcome_eq(settle_res, vctx.HostWaitOutcome.DeviceIdleConfirmed) {
                    zui_vk.RendererDestroyStatus.DestroyedAfterDeviceIdle
                } else {
                    zui_vk.RendererDestroyStatus.Destroyed
                };
            }
        }

        let in_flight = self.zui.in_flight_slot_count();
        if in_flight == 0 {
            if !self.host.destroyed_vulkan_handles && self.host.ready {
                let idle_rc = self.host.wait_device_idle_rc();
                if idle_rc == vctx.vk_error_device_lost() {
                    let _ = self.dev_state.on_device_lost(self.device_id);
                    self.host.drain_device_for_device_lost_teardown();
                    st = self.zui.destroy_on_device_lost();
                    let _ = self.host.destroy();
                    self.initialized = false;
                    return st;
                }
                if idle_rc != vctx.vk_success() {
                    self.zui.mark_device_wait_failed();
                    self.host.destroy_skipped_in_flight = true;
                    return zui_vk.RendererDestroyStatus.BusyInFlightDeferred;
                }
            }
            st = self.zui.try_destroy();
            if !self.host.destroy() {
                self.host.destroy_skipped_in_flight = true;
                return zui_vk.RendererDestroyStatus.BusyInFlightDeferred;
            }
            self.initialized = false;
            return st;
        }

        let idle_rc = self.host.wait_device_idle_rc();
        if idle_rc == vctx.vk_success() {
            st = self.zui.destroy_after_device_idle(true);
            let _ = self.host.destroy();
            self.initialized = false;
            return st;
        }
        if idle_rc == vctx.vk_error_device_lost() {
            let _ = self.dev_state.on_device_lost(self.device_id);
            self.host.drain_device_for_device_lost_teardown();
            st = self.zui.destroy_on_device_lost();
            let _ = self.host.destroy();
            self.initialized = false;
            return st;
        }

        self.zui.mark_device_wait_failed();
        st = self.zui.destroy_after_device_idle(false);
        self.host.destroy_skipped_in_flight = true;
        return st;
    }
}

// ============================================================================
// Pixel Analysis Helpers for Mode 3 Verification
// ============================================================================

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

fn pixel_is_gold(px: zui_vk.RgbaPixel) -> bool {
    return abs_diff_u8(px.r, 255u8) <= 12
        && abs_diff_u8(px.g, 214u8) <= 12
        && abs_diff_u8(px.b, 20u8) <= 12;
}

fn count_diff_pixels_in_region(
    a: [u8]^,
    b: [u8]^,
    w: u32,
    h: u32,
    hud_x0: u32,
    hud_y0: u32,
    hud_x1: u32,
    hud_y1: u32,
    inside_hud: bool
) -> i64 {
    var changed: i64 = 0;
    var y: u32 = 0u32;
    while y < h {
        var x: u32 = 0u32;
        while x < w {
            let in_rect = x >= hud_x0 && x < hud_x1 && y >= hud_y0 && y < hud_y1;
            if in_rect == inside_hud {
                let idx = (i64(y) * i64(w) + i64(x)) * 4;
                if idx + 2 < a.len() && idx + 2 < b.len() {
                    let dr = abs_diff_u8(a[idx], b[idx]);
                    let dg = abs_diff_u8(a[idx + 1], b[idx + 1]);
                    let db = abs_diff_u8(a[idx + 2], b[idx + 2]);
                    if dr + dg + db > 12 {
                        changed += 1;
                    }
                }
            }
            x += 1u32;
        }
        y += 1u32;
    }
    return changed;
}

fn count_bright_pixels_in_box(
    buf: [u8]^,
    w: u32,
    h: u32,
    x0: u32,
    y0: u32,
    x1: u32,
    y1: u32,
    min_luma: i64
) -> i64 {
    var cnt: i64 = 0;
    var y = y0;
    while y < y1 && y < h {
        var x = x0;
        while x < x1 && x < w {
            let px = sample_rgba(buf, w, h, x, y);
            let luma = i64(px.r) + i64(px.g) + i64(px.b);
            if luma >= min_luma {
                cnt += 1;
            }
            x += 1u32;
        }
        y += 1u32;
    }
    return cnt;
}

pub struct InteractiveHudRunSummary {
    pub ok: bool,
    pub error_stage: i32,
    pub frames_rendered: u64,
    pub host_queue_submits: u64,
    pub submitted_frames: u64,
    pub completed_frames: u64,
    pub reclaimed_slots: u64,
    pub in_flight_at_shutdown: i64,
    pub gfx_completed_tickets: u64,
    pub gfx_active_slots: i64,
    pub clean_destroy_status_destroyed: bool,
    pub destroyed_gpu_resources: bool,
    pub zui_devices_created: u64,
    pub zui_queues_submitted: u64,
    pub zui_render_passes_ended: u64,
    pub pipelines_created: u64,
    pub pipeline_cache_hits: u64,
    pub prepass_uploads_total: u64,
    pub in_pass_uploads_total: u64,
    pub degraded_f1: u64,
    pub degraded_f2: u64,
    pub degraded_f3: u64,
    pub degraded_f4_hidpi: u64,
    pub gpu_ready_glyphs_f1: u32,
    pub gpu_ready_glyphs_f4_hidpi: u32,
    pub hud_events_routed: u64,
    pub host_camera_events_routed: u64,
    pub workbench_tree_rebuilds: u64,
    pub workbench_zss_reparses: u64,
    pub high_refresh_before: bool,
    pub high_refresh_after: bool,
    pub slider_width_before: f64,
    pub slider_width_after: f64,
    pub ime_commit_count: u64,
    pub display_name_matches_cjk: bool,
    pub camera_yaw_after_hud_clicks: f64,
    pub camera_yaw_after_3d_drag: f64,
    pub camera_pitch_after_3d_drag: f64,
    pub diff_f1_f2_inside_hud: i64,
    pub diff_f1_f2_outside_hud: i64,
    pub diff_f2_f3_outside_hud: i64,
    pub diff_f2_f3_inside_hud: i64,
    pub fg_gold_intact_all_4_frames: bool,
    pub hidpi_f4_width: u32,
    pub hidpi_f4_height: u32,
    pub hidpi_f4_bright_text_px: i64,
    pub freetype_active: bool,
    pub host_resizes: u64,
    pub frame1_us: u64,
    pub frame2_us: u64,
    pub frame3_us: u64,
    pub frame4_us: u64,
    pub adapter_name: Vec<u8>,
    pub execution_tier: Vec<u8>,
    pub target_format: u32,
    pub channel_order: zui_vk.TargetChannelOrder,
}

impl InteractiveHudRunSummary {
    pub fn failed(stage: i32) -> InteractiveHudRunSummary {
        return InteractiveHudRunSummary {
            ok: false,
            error_stage: stage,
            frames_rendered: 0u64,
            host_queue_submits: 0u64,
            submitted_frames: 0u64,
            completed_frames: 0u64,
            reclaimed_slots: 0u64,
            in_flight_at_shutdown: -1,
            gfx_completed_tickets: 0u64,
            gfx_active_slots: -1,
            clean_destroy_status_destroyed: false,
            destroyed_gpu_resources: false,
            zui_devices_created: 0u64,
            zui_queues_submitted: 0u64,
            zui_render_passes_ended: 0u64,
            pipelines_created: 0u64,
            pipeline_cache_hits: 0u64,
            prepass_uploads_total: 0u64,
            in_pass_uploads_total: 0u64,
            degraded_f1: 0u64,
            degraded_f2: 0u64,
            degraded_f3: 0u64,
            degraded_f4_hidpi: 0u64,
            gpu_ready_glyphs_f1: 0u32,
            gpu_ready_glyphs_f4_hidpi: 0u32,
            hud_events_routed: 0u64,
            host_camera_events_routed: 0u64,
            workbench_tree_rebuilds: 0u64,
            workbench_zss_reparses: 0u64,
            high_refresh_before: false,
            high_refresh_after: false,
            slider_width_before: 0.0,
            slider_width_after: 0.0,
            ime_commit_count: 0u64,
            display_name_matches_cjk: false,
            camera_yaw_after_hud_clicks: 0.0,
            camera_yaw_after_3d_drag: 0.0,
            camera_pitch_after_3d_drag: 0.0,
            diff_f1_f2_inside_hud: 0,
            diff_f1_f2_outside_hud: 0,
            diff_f2_f3_outside_hud: 0,
            diff_f2_f3_inside_hud: 0,
            fg_gold_intact_all_4_frames: false,
            hidpi_f4_width: 0u32,
            hidpi_f4_height: 0u32,
            hidpi_f4_bright_text_px: 0,
            freetype_active: false,
            host_resizes: 0u64,
            frame1_us: 0u64,
            frame2_us: 0u64,
            frame3_us: 0u64,
            frame4_us: 0u64,
            adapter_name: Vec.new(),
            execution_tier: Vec.new(),
            target_format: zui_vk.vk_format_r8g8b8a8_srgb(),
            channel_order: zui_vk.TargetChannelOrder.Rgba,
        };
    }
}

pub fn run_interactive_3d_hud(shader_dir: [u8]^, out_dir: [u8]^) -> InteractiveHudRunSummary {
    return run_interactive_3d_hud_with_format(shader_dir, out_dir, zui_vk.vk_format_r8g8b8a8_srgb());
}

pub fn run_interactive_3d_hud_with_format(
    shader_dir: [u8]^,
    out_dir: [u8]^,
    color_format: u32
) -> InteractiveHudRunSummary {
    let hud_rect = zui_abi.RectF.new(24.0, 24.0, 480.0, 340.0);
    var session = Interactive3DHudSession.create_with_format(shader_dir, 768.0, 480.0, hud_rect, color_format);
    if !session.initialized {
        let _ = session.shutdown();
        return InteractiveHudRunSummary.failed(1);
    }

    let adapter_name = clone_bytes(session.host.adapter.device_name.as_slice());
    let exec_tier = clone_bytes(session.host.adapter.execution_tier_label());
    let target_fmt = session.host.color_format;
    let target_order = session.host.channel_order;
    let ft_active = session.freetype_active;

    // --- Frame 1 (100% DPI: 768x480) ---
    let high_refresh_before = session.workbench.is_high_refresh_enabled();
    let slider_before = session.workbench.slider_width_px();
    let f1 = session.render_frame();
    if !f1.ok {
        let _ = session.shutdown();
        return InteractiveHudRunSummary.failed(10 + f1.error_stage);
    }
    let fg1 = pixel_is_gold(sample_rgba(f1.rgba_pixels.as_slice(), f1.phys_width, f1.phys_height, 486u32, 352u32));
    if out_dir.len() > 0 {
        let p1 = join_out_path(out_dir, "frame1_hud_100pct.ppm");
        if !vctx.write_display_ppm(
            f1.raw_pixels.as_slice(),
            f1.phys_width,
            f1.phys_height,
            session.host.color_encoding,
            session.host.channel_order,
            p1.as_slice()
        ) {
            let _ = session.shutdown();
            return InteractiveHudRunSummary.failed(81);
        }
    }

    // --- Input Event 1 (Inside HUD): Toggle "启用高刷新帧限" 60Hz -> 120Hz ---
    let r_sw = session.click_hud_node_center(session.workbench.high_refresh_switch_node_id);
    if !input_route_target_eq(r_sw.target, InputRouteTarget.HudConsumed) || r_sw.camera_changed {
        let _ = session.shutdown();
        return InteractiveHudRunSummary.failed(20);
    }
    let high_refresh_after = session.workbench.is_high_refresh_enabled();

    // --- Frame 2 (100% DPI: SAME SettingsWorkbench & 3D Host) ---
    let f2 = session.render_frame();
    if !f2.ok {
        let _ = session.shutdown();
        return InteractiveHudRunSummary.failed(21 + f2.error_stage);
    }
    let fg2 = pixel_is_gold(sample_rgba(f2.rgba_pixels.as_slice(), f2.phys_width, f2.phys_height, 486u32, 352u32));
    let diff_f1_f2_in = count_diff_pixels_in_region(
        f1.rgba_pixels.as_slice(), f2.rgba_pixels.as_slice(),
        768u32, 480u32, 24u32, 24u32, 504u32, 364u32, true
    );
    let diff_f1_f2_out = count_diff_pixels_in_region(
        f1.rgba_pixels.as_slice(), f2.rgba_pixels.as_slice(),
        768u32, 480u32, 24u32, 24u32, 504u32, 364u32, false
    );
    if out_dir.len() > 0 {
        let p2 = join_out_path(out_dir, "frame2_hud_120hz.ppm");
        if !vctx.write_display_ppm(
            f2.raw_pixels.as_slice(),
            f2.phys_width,
            f2.phys_height,
            session.host.color_encoding,
            session.host.channel_order,
            p2.as_slice()
        ) {
            let _ = session.shutdown();
            return InteractiveHudRunSummary.failed(82);
        }
    }

    // --- Input Event 2 (Inside HUD): Slider Drag (200 -> 330) + CJK IME Edit ("极速画质") ---
    let r_sl = session.drag_slider_via_pointer(190.0, 275.0, 330.0);
    if !input_route_target_eq(r_sl.target, InputRouteTarget.HudConsumed) || r_sl.camera_changed {
        let _ = session.shutdown();
        return InteractiveHudRunSummary.failed(30);
    }
    let slider_after = session.workbench.slider_width_px();

    let cjk_ok = session.edit_display_name_cjk("huazhi", "极速画质");
    if !cjk_ok {
        let _ = session.shutdown();
        return InteractiveHudRunSummary.failed(31);
    }
    let dn_str = session.workbench.display_name_text();
    let dn_matches = bytes_eq(string.as_bytes(dn_str^), "极速画质");
    let yaw_after_hud = session.camera_yaw;

    // --- Input Event 3 (Outside HUD): 3D Host Camera Drag ---
    let r_cam = session.drag_3d_camera_outside_hud(600.0, 180.0, 660.0, 215.0, 720.0, 255.0);
    if !input_route_target_eq(r_cam.target, InputRouteTarget.Host3DCamera) || !r_cam.camera_changed {
        let _ = session.shutdown();
        return InteractiveHudRunSummary.failed(35);
    }
    // Verify outside-HUD camera drag did NOT flip HUD state
    if session.workbench.is_high_refresh_enabled() != high_refresh_after {
        let _ = session.shutdown();
        return InteractiveHudRunSummary.failed(36);
    }
    let yaw_after_3d = session.camera_yaw;
    let pitch_after_3d = session.camera_pitch;

    // --- Frame 3 (100% DPI: Updated 3D Camera Scene + Live Slider & CJK Text HUD) ---
    let f3 = session.render_frame();
    if !f3.ok {
        let _ = session.shutdown();
        return InteractiveHudRunSummary.failed(40 + f3.error_stage);
    }
    let fg3 = pixel_is_gold(sample_rgba(f3.rgba_pixels.as_slice(), f3.phys_width, f3.phys_height, 486u32, 352u32));
    let diff_f2_f3_out = count_diff_pixels_in_region(
        f2.rgba_pixels.as_slice(), f3.rgba_pixels.as_slice(),
        768u32, 480u32, 24u32, 24u32, 504u32, 364u32, false
    );
    let diff_f2_f3_in = count_diff_pixels_in_region(
        f2.rgba_pixels.as_slice(), f3.rgba_pixels.as_slice(),
        768u32, 480u32, 24u32, 24u32, 504u32, 364u32, true
    );
    if out_dir.len() > 0 {
        let p3 = join_out_path(out_dir, "frame3_camera_and_cjk.ppm");
        if !vctx.write_display_ppm(
            f3.raw_pixels.as_slice(),
            f3.phys_width,
            f3.phys_height,
            session.host.color_encoding,
            session.host.channel_order,
            p3.as_slice()
        ) {
            let _ = session.shutdown();
            return InteractiveHudRunSummary.failed(83);
        }
    }

    // --- Frame 4 (125% HiDPI Resize: 768x480 -> 960x600 physical, SAME VkDevice & ZuiVulkanRenderer!) ---
    if !session.set_dpi_scale_and_resize(1.25) {
        let _ = session.shutdown();
        return InteractiveHudRunSummary.failed(50);
    }
    let f4 = session.render_frame();
    if !f4.ok {
        let _ = session.shutdown();
        return InteractiveHudRunSummary.failed(51 + f4.error_stage);
    }
    // Scaled foreground gold marker pixel: (486 * 1.25, 352 * 1.25) = (607, 440)
    let fg4 = pixel_is_gold(sample_rgba(f4.rgba_pixels.as_slice(), f4.phys_width, f4.phys_height, 607u32, 440u32));
    // Measure bright rendered Chinese HUD text pixels inside scaled HUD rect (30..630, 30..455)
    let f4_bright_text = count_bright_pixels_in_box(
        f4.rgba_pixels.as_slice(), f4.phys_width, f4.phys_height,
        36u32, 36u32, 620u32, 445u32, 520
    );
    if out_dir.len() > 0 {
        let p4 = join_out_path(out_dir, "frame4_hidpi_125pct.ppm");
        if !vctx.write_display_ppm(
            f4.raw_pixels.as_slice(),
            f4.phys_width,
            f4.phys_height,
            session.host.color_encoding,
            session.host.channel_order,
            p4.as_slice()
        ) {
            let _ = session.shutdown();
            return InteractiveHudRunSummary.failed(84);
        }
    }

    // Collect pre-shutdown telemetry & verify 0 in-flight slots before `try_destroy()`
    let frames_rendered = session.frames_rendered;
    let host_submits = session.host.host_queue_submits;
    let submitted_frames = session.zui.submitted_frames;
    let completed_frames = session.zui.completed_frames;
    let reclaimed_slots = session.zui.reclaimed_slots;
    let in_flight_before_destroy = session.zui.in_flight_slot_count();
    let gfx_completed = session.dev_state.total_completed_tickets;
    let gfx_active = session.dev_state.active_slot_count();
    let zui_devs = session.zui.zui_devices_created;
    let zui_qsub = session.zui.zui_queues_submitted;
    let zui_rpend = session.zui.zui_render_passes_ended;
    let pipes_created = session.zui.pipelines_created_count;
    let pipe_hits = session.zui.pipeline_cache_hits;
    let prepass_up = session.zui.prepass_uploads_count;
    let inpass_up = session.zui.in_pass_uploads_count;
    let hud_evts = session.hud_events_routed;
    let cam_evts = session.host_camera_events_routed;
    let wb_rebuilds = session.workbench.tree_rebuilds;
    let wb_reparses = session.workbench.zss_reparses;
    let ime_commits = session.workbench.ime_commit_count;
    let host_resizes = session.host.resize_count;

    // Clean shutdown: try_destroy() MUST return `Destroyed`
    let destroy_st = session.shutdown();
    let clean_destroyed = zui_vk.renderer_destroy_status_eq(destroy_st, zui_vk.RendererDestroyStatus.Destroyed);
    let gpu_freed = session.zui.destroyed_gpu_resources;

    return InteractiveHudRunSummary {
        ok: true,
        error_stage: 0,
        frames_rendered: frames_rendered,
        host_queue_submits: host_submits,
        submitted_frames: submitted_frames,
        completed_frames: completed_frames,
        reclaimed_slots: reclaimed_slots,
        in_flight_at_shutdown: in_flight_before_destroy,
        gfx_completed_tickets: gfx_completed,
        gfx_active_slots: gfx_active,
        clean_destroy_status_destroyed: clean_destroyed,
        destroyed_gpu_resources: gpu_freed,
        zui_devices_created: zui_devs,
        zui_queues_submitted: zui_qsub,
        zui_render_passes_ended: zui_rpend,
        pipelines_created: pipes_created,
        pipeline_cache_hits: pipe_hits,
        prepass_uploads_total: prepass_up,
        in_pass_uploads_total: inpass_up,
        degraded_f1: f1.degraded_missing_glyphs,
        degraded_f2: f2.degraded_missing_glyphs,
        degraded_f3: f3.degraded_missing_glyphs,
        degraded_f4_hidpi: f4.degraded_missing_glyphs,
        gpu_ready_glyphs_f1: f1.gpu_ready_glyphs,
        gpu_ready_glyphs_f4_hidpi: f4.gpu_ready_glyphs,
        hud_events_routed: hud_evts,
        host_camera_events_routed: cam_evts,
        workbench_tree_rebuilds: wb_rebuilds,
        workbench_zss_reparses: wb_reparses,
        high_refresh_before: high_refresh_before,
        high_refresh_after: high_refresh_after,
        slider_width_before: slider_before,
        slider_width_after: slider_after,
        ime_commit_count: ime_commits,
        display_name_matches_cjk: dn_matches,
        camera_yaw_after_hud_clicks: yaw_after_hud,
        camera_yaw_after_3d_drag: yaw_after_3d,
        camera_pitch_after_3d_drag: pitch_after_3d,
        diff_f1_f2_inside_hud: diff_f1_f2_in,
        diff_f1_f2_outside_hud: diff_f1_f2_out,
        diff_f2_f3_outside_hud: diff_f2_f3_out,
        diff_f2_f3_inside_hud: diff_f2_f3_in,
        fg_gold_intact_all_4_frames: fg1 && fg2 && fg3 && fg4,
        hidpi_f4_width: f4.phys_width,
        hidpi_f4_height: f4.phys_height,
        hidpi_f4_bright_text_px: f4_bright_text,
        freetype_active: ft_active,
        host_resizes: host_resizes,
        frame1_us: f1.frame_time_us,
        frame2_us: f2.frame_time_us,
        frame3_us: f3.frame_time_us,
        frame4_us: f4.frame_time_us,
        adapter_name: adapter_name,
        execution_tier: exec_tier,
        target_format: target_fmt,
        channel_order: target_order,
    };
}

pub fn verify_interactive_3d_hud_summary(s: InteractiveHudRunSummary^) -> i32 {
    if !s.ok { return 1; }
    // 1. Same-device borrowed-pass authority invariants
    if s.zui_devices_created != 0u64 || s.zui_queues_submitted != 0u64 || s.zui_render_passes_ended != 0u64 {
        return 2;
    }
    if s.in_pass_uploads_total != 0u64 || s.prepass_uploads_total == 0u64 { return 3; }
    // 2. Multi-frame exact lifecycle & lease recycling (4 frames, 4 submits, 4 completions, 4 recycles, 0 in-flight)
    if s.frames_rendered != 4u64 || s.host_queue_submits != 4u64 { return 4; }
    if s.submitted_frames != 4u64 || s.completed_frames != 4u64 || s.reclaimed_slots != 4u64 { return 5; }
    if s.in_flight_at_shutdown != 0 || s.gfx_completed_tickets != 4u64 || s.gfx_active_slots != 0 { return 6; }
    if !s.clean_destroy_status_destroyed || !s.destroyed_gpu_resources { return 7; }
    // 3. Pipeline cache & single-mount SettingsWorkbench invariants
    if s.pipelines_created != 2u64 || s.pipeline_cache_hits != 4u64 { return 8; }
    if s.workbench_tree_rebuilds != 1u64 || s.workbench_zss_reparses != 0u64 { return 9; }
    // 4. Input routing isolation & live business state mutations
    if s.high_refresh_before || !s.high_refresh_after { return 10; }
    if zui_abi.f64_abs(s.slider_width_before - 200.0) > 0.5 || zui_abi.f64_abs(s.slider_width_after - 330.0) > 1.0 {
        return 11;
    }
    if s.ime_commit_count != 1u64 || !s.display_name_matches_cjk { return 12; }
    if zui_abi.f64_abs(s.camera_yaw_after_hud_clicks) > 1.0e-6 { return 13; }
    if zui_abi.f64_abs(s.camera_yaw_after_3d_drag) < 0.5 || zui_abi.f64_abs(s.camera_pitch_after_3d_drag) < 0.2 {
        return 14;
    }
    if s.hud_events_routed < 8u64 || s.host_camera_events_routed < 4u64 { return 15; }
    // 5. Real GPU pixel diffs:
    //    Frame 1 vs Frame 2: > 500 changed pixels strictly inside HUD, 0 outside HUD
    if s.diff_f1_f2_inside_hud <= 500 || s.diff_f1_f2_outside_hud != 0 { return 16; }
    //    Frame 2 vs Frame 3: massive 3D background shift outside HUD + slider/CJK visual update inside HUD
    if s.diff_f2_f3_outside_hud <= 2000 || s.diff_f2_f3_inside_hud <= 500 { return 17; }
    // 6. 3D foreground gold marker preserved on top of ZUI HUD across ALL 4 frames
    if !s.fg_gold_intact_all_4_frames { return 18; }
    // 7. 125% HiDPI Frame 4: exact 960x600 physical target, 0 degraded glyphs, bright CJK text pixels > 0
    if s.hidpi_f4_width != 960u32 || s.hidpi_f4_height != 600u32 || s.host_resizes != 1u64 { return 19; }
    if s.degraded_f1 != 0u64 || s.degraded_f2 != 0u64 || s.degraded_f3 != 0u64 || s.degraded_f4_hidpi != 0u64 {
        return 20;
    }
    if s.gpu_ready_glyphs_f1 == 0u32 || s.gpu_ready_glyphs_f4_hidpi == 0u32 || s.hidpi_f4_bright_text_px < 400 {
        return 21;
    }
    return 0;
}

pub fn print_interactive_hud_summary(s: InteractiveHudRunSummary^) {
    let _ = io.println("=== ZUI Mode 3: Formal Interactive 3D Settings Panel HUD (4-Frame Live Vulkan) ===");
    println_kv_str("  adapter: ", s.adapter_name.as_slice());
    println_kv_str("  execution_tier: ", s.execution_tier.as_slice());
    println_kv_str("  target_format: ", zui_vk.vk_format_label(s.target_format));
    println_kv_str("  glyph_rasterizer: ", if s.freetype_active { "FreeType 2 + HarfBuzz (real CJK outlines)" } else { "procedural fallback" });
    println_kv_us("  frame1_100pct_cold: ", s.frame1_us);
    println_kv_us("  frame2_100pct_120hz: ", s.frame2_us);
    println_kv_us("  frame3_100pct_3d_cam_cjk: ", s.frame3_us);
    println_kv_us("  frame4_125pct_hidpi: ", s.frame4_us);

    var life_line: Vec<u8> = Vec.new();
    push_bytes(life_line~, "  lifecycle: frames="); push_u64(life_line~, s.frames_rendered);
    push_bytes(life_line~, " host_submits="); push_u64(life_line~, s.host_queue_submits);
    push_bytes(life_line~, " submitted="); push_u64(life_line~, s.submitted_frames);
    push_bytes(life_line~, " completed="); push_u64(life_line~, s.completed_frames);
    push_bytes(life_line~, " reclaimed="); push_u64(life_line~, s.reclaimed_slots);
    push_bytes(life_line~, " in_flight_end="); push_i64(life_line~, s.in_flight_at_shutdown);
    push_bytes(life_line~, " destroy="); push_bytes(life_line~, if s.clean_destroy_status_destroyed { "Destroyed" } else { "NOT_DESTROYED" });
    let _ = io.println(life_line.as_slice());

    var auth: Vec<u8> = Vec.new();
    push_bytes(auth~, "  authority: zui_devices="); push_u64(auth~, s.zui_devices_created);
    push_bytes(auth~, " zui_submits="); push_u64(auth~, s.zui_queues_submitted);
    push_bytes(auth~, " zui_pass_ends="); push_u64(auth~, s.zui_render_passes_ended);
    push_bytes(auth~, " prepass_uploads="); push_u64(auth~, s.prepass_uploads_total);
    push_bytes(auth~, " in_pass_uploads="); push_u64(auth~, s.in_pass_uploads_total);
    push_bytes(auth~, " pipelines_created="); push_u64(auth~, s.pipelines_created);
    push_bytes(auth~, " cache_hits="); push_u64(auth~, s.pipeline_cache_hits);
    let _ = io.println(auth.as_slice());

    var routing: Vec<u8> = Vec.new();
    push_bytes(routing~, "  routing: hud_events="); push_u64(routing~, s.hud_events_routed);
    push_bytes(routing~, " camera_events="); push_u64(routing~, s.host_camera_events_routed);
    push_bytes(routing~, " wb_rebuilds="); push_u64(routing~, s.workbench_tree_rebuilds);
    push_bytes(routing~, " zss_reparses="); push_u64(routing~, s.workbench_zss_reparses);
    push_bytes(routing~, " high_refresh="); push_bytes(routing~, if s.high_refresh_before { "120Hz" } else { "60Hz" });
    push_bytes(routing~, "->"); push_bytes(routing~, if s.high_refresh_after { "120Hz" } else { "60Hz" });
    push_bytes(routing~, " slider_px="); push_i64(routing~, i64(zui_abi.f64_round(s.slider_width_before)));
    push_bytes(routing~, "->"); push_i64(routing~, i64(zui_abi.f64_round(s.slider_width_after)));
    push_bytes(routing~, " ime_commits="); push_u64(routing~, s.ime_commit_count);
    let _ = io.println(routing.as_slice());

    var pixels: Vec<u8> = Vec.new();
    push_bytes(pixels~, "  pixel_diffs: f1_f2_in_hud="); push_i64(pixels~, s.diff_f1_f2_inside_hud);
    push_bytes(pixels~, " f1_f2_out_hud="); push_i64(pixels~, s.diff_f1_f2_outside_hud);
    push_bytes(pixels~, " f2_f3_out_hud="); push_i64(pixels~, s.diff_f2_f3_outside_hud);
    push_bytes(pixels~, " f2_f3_in_hud="); push_i64(pixels~, s.diff_f2_f3_inside_hud);
    push_bytes(pixels~, " fg_gold_4frames="); push_bytes(pixels~, if s.fg_gold_intact_all_4_frames { "INTACT" } else { "BROKEN" });
    let _ = io.println(pixels.as_slice());

    var hidpi: Vec<u8> = Vec.new();
    push_bytes(hidpi~, "  hidpi_125pct: size="); push_u64(hidpi~, u64(s.hidpi_f4_width));
    push_bytes(hidpi~, "x"); push_u64(hidpi~, u64(s.hidpi_f4_height));
    push_bytes(hidpi~, " gpu_ready_glyphs_f1="); push_u64(hidpi~, u64(s.gpu_ready_glyphs_f1));
    push_bytes(hidpi~, " gpu_ready_glyphs_f4="); push_u64(hidpi~, u64(s.gpu_ready_glyphs_f4_hidpi));
    push_bytes(hidpi~, " degraded_f1..f4="); push_u64(hidpi~, s.degraded_f1);
    push_bytes(hidpi~, "/"); push_u64(hidpi~, s.degraded_f2);
    push_bytes(hidpi~, "/"); push_u64(hidpi~, s.degraded_f3);
    push_bytes(hidpi~, "/"); push_u64(hidpi~, s.degraded_f4_hidpi);
    push_bytes(hidpi~, " bright_text_px="); push_i64(hidpi~, s.hidpi_f4_bright_text_px);
    let _ = io.println(hidpi.as_slice());

    let _ = io.println("  honest_boundary: Executed via real multi-frame Lavapipe software Vulkan with host-driven input routing; physical GPU hardware perf & live OS window swapchain presentation are separate follow-up milestones.");
}

pub fn run_interactive_mode_cli(shader_dir: [u8]^, out_dir: [u8]^) -> i32 {
    let sum = run_interactive_3d_hud(shader_dir, out_dir);
    if !sum.ok {
        println_kv_u64("FAIL Mode 3 Interactive 3D HUD error_stage=", u64(sum.error_stage));
        return 100 + sum.error_stage;
    }
    print_interactive_hud_summary(sum^);
    let rc = verify_interactive_3d_hud_summary(sum^);
    if rc != 0 {
        println_kv_u64("FAIL Mode 3 Interactive 3D HUD assertion code=", u64(rc));
        return 200 + rc;
    }
    if out_dir.len() > 0 {
        println_kv_str("  ppm_snapshots_dir: ", out_dir);
    }
    let _ = io.println("ZUI_W2_INTERACTIVE_SETTINGS_3D_HUD_PASS");
    return 0;
}

pub fn main() -> i32 {
    var out_batch_ppm: Vec<u8> = Vec.new();
    var out_hud_ppm: Vec<u8> = Vec.new();
    var out_dir: Vec<u8> = Vec.new();
    var shader_dir: Vec<u8> = Vec.new();
    var interactive_hud = false;

    let argc = env.arg_count();
    var i: i64 = 1;
    while i < argc {
        env.arg(i) match {
            Option.Some(a) => {
                let s = a.as_slice();
                if bytes_eq(s, "--out-batch-ppm") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(v) => { out_batch_ppm = v; }
                        Option.None() => {}
                    };
                } else if bytes_eq(s, "--out-hud-ppm") && i + 1 < argc {
                    i += 1;
                    env.arg(i) match {
                        Option.Some(v) => { out_hud_ppm = v; }
                        Option.None() => {}
                    };
                } else if bytes_eq(s, "--interactive-hud") {
                    interactive_hud = true;
                } else if bytes_eq(s, "--out-dir") && i + 1 < argc {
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

    if interactive_hud {
        return run_interactive_mode_cli(shader_dir.as_slice(), out_dir.as_slice());
    }
    return run_all_modes(shader_dir.as_slice(), out_batch_ppm.as_slice(), out_hud_ppm.as_slice());
}
