// ZUI Workstream W2 Runnable Verifiable Binary (`apps/vulkan_hud_host`):
// Executes BOTH real native Vulkan 1.3 modes on the active GPU/Lavapipe driver:
//   Mode 1: Standalone Device Batch Draw (scissor clip, premul alpha blend, prepared glyph atlas,
//           degraded missing glyph, cold pipeline creation vs steady-state cached frame)
//   Mode 2: Same-Device 3D Host Borrowed-Pass HUD (3D scene -> ZUI HUD -> foreground 3D marker
//           inside ONE open VkRenderPass and ONE vkQueueSubmit, 0 ZUI devices/submits/pass-ends)
//
// CLI:
//   --out-batch-ppm <path>  Export Mode 1 real GPU readback image as P6 PPM
//   --out-hud-ppm <path>    Export Mode 2 real GPU readback image as P6 PPM
//   --shader-dir <path>     Override directory containing compiled *.spv binaries

import std.env as env;
import std.io as io;
import zui_vulkan_backend as zui_vk;

fn bytes_eq(a: [u8]^, b: [u8]^) -> bool {
    if a.len() != b.len() { return false; }
    var i: i64 = 0;
    while i < a.len() {
        if a[i] != b[i] { return false; }
        i += 1;
    }
    return true;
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
    println_kv_str("  target_format: ", "VK_FORMAT_R8G8B8A8_UNORM (37)");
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

pub fn main() -> i32 {
    var out_batch_ppm: Vec<u8> = Vec.new();
    var out_hud_ppm: Vec<u8> = Vec.new();
    var shader_dir: Vec<u8> = Vec.new();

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

    return run_all_modes(shader_dir.as_slice(), out_batch_ppm.as_slice(), out_hud_ppm.as_slice());
}
