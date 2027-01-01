// ZUI Native Vulkan 1.3 Batch Renderer & Borrowed-Pass 3D Host Harness (`zui_vulkan_backend`).
// Standalone leaf package depending ONLY on `zui_abi`, `zui_2d`, `zui_text`, `zui_gfx`.
// ZERO X11, Wayland, Win32, or Inspector dependencies; NEVER imported by Win64 targets.
//
// Two cleanly separated components:
//   1. `ZuiVulkanRenderer`: Borrows host `VkDevice` + `VkRenderPass` (NEVER creates a VkDevice,
//      window, event loop, or calls vkQueueSubmit / vkCmdEndRenderPass!). Prepares GPU instance
//      buffers & R8 glyph atlas strictly BEFORE the render pass, records only legal in-pass
//      batch commands, and separates submitted / completed / reclaimed ticket-owned ring slots.
//   2. `VulkanHostHarness`: Simulated external 3D host owning VkInstance, VkPhysicalDevice,
//      VkDevice, VkQueue, offscreen VK_FORMAT_R8G8B8A8_UNORM image/framebuffer, VkRenderPass,
//      VkFence, and its own `host_3d_scene` SPIR-V pipeline. Executes both Mode 1 (Standalone
//      Device Batch Draw) and Mode 2 (Same-Device 3D Host Borrowed-Pass HUD).

import zui_abi;
import zui_2d;
import zui_text;
import zui_gfx;
import std.fs as fs;
import std.io as io;

extern "C" fn dlopen(filename: u8^&, flags: i32) -> c_handle;
extern "C" fn dlsym(handle: c_handle, symbol: u8^&) -> c_handle;
extern "C" fn dlclose(handle: c_handle) -> i32;
extern "C" fn memcpy(dst: c_handle, src: u8^&, n: usize) -> c_handle;
extern "C" fn clock_gettime(clk_id: i32, tp: i64~&) -> i32;

pub fn package_version() -> u32 {
    return 602u32;
}

pub fn monotonic_now_ns() -> u64 {
    var ts: [i64; 2] = [0, 0];
    var rc: i32 = -1;
    trust {
        rc = clock_gettime(1, ts[0].~&);
    }
    if rc != 0 || ts[0] < 0 || ts[1] < 0 {
        return 0u64;
    }
    return u64(ts[0]) *% 1000000000u64 +% u64(ts[1]);
}

// ============================================================================
// Part 1: C-ABI Aligned Struct Packing Helpers (Verified Linux x86_64)
// ============================================================================

fn make_cstr(s: [u8]^) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(s.len() + 1);
    var i: i64 = 0;
    while i < s.len() {
        out.push(s[i]);
        i += 1;
    }
    out.push(0u8);
    return out;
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

fn join_path(dir: [u8]^, file: [u8]^) -> Vec<u8> {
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

pub fn resolve_shader_dir(hint: [u8]^) -> Vec<u8> {
    if hint.len() > 0 {
        let probe = join_path(hint, "zui_rect_sdf.vert.spv");
        if fs.exists(probe.as_slice()) {
            return clone_bytes(hint);
        }
    }
    let c0 = "shaders/compiled";
    if fs.exists(join_path(c0, "zui_rect_sdf.vert.spv").as_slice()) {
        return clone_bytes(c0);
    }
    let c1 = "../shaders/compiled";
    if fs.exists(join_path(c1, "zui_rect_sdf.vert.spv").as_slice()) {
        return clone_bytes(c1);
    }
    let c2 = "../../shaders/compiled";
    if fs.exists(join_path(c2, "zui_rect_sdf.vert.spv").as_slice()) {
        return clone_bytes(c2);
    }
    return clone_bytes(c0);
}

fn u64_buf_addr(buf: [u64]^) -> u64 {
    trust {
        var p = buf[0].^&;
        return (p.^&.cast.<u64>()).*;
    }
}

fn u8_buf_addr(buf: [u8]^) -> u64 {
    trust {
        var p = buf[0].^&;
        return (p.^&.cast.<u64>()).*;
    }
}

fn c_handle_to_u64(h: c_handle) -> u64 {
    var x = h;
    trust {
        return (x.^&.cast.<u64>()).*;
    }
}

fn u64_to_c_handle(v: u64) -> c_handle {
    var x = v;
    trust {
        return (x.^&.cast.<c_handle>()).*;
    }
}

fn w_u32(buf: [u64]~, byte_off: i64, v: u32) {
    trust {
        let base = (buf[0].~&).cast.<u8>();
        let p = base.add(usize(byte_off));
        p.add(0usize).* = u8(v & 255u32);
        p.add(1usize).* = u8((v >> 8u32) & 255u32);
        p.add(2usize).* = u8((v >> 16u32) & 255u32);
        p.add(3usize).* = u8((v >> 24u32) & 255u32);
    }
}

fn w_i32(buf: [u64]~, byte_off: i64, v: i32) {
    var x = v;
    var bits: u32 = 0u32;
    trust { bits = (x.^&.cast.<u32>()).*; }
    w_u32(buf, byte_off, bits);
}

fn w_f32(buf: [u64]~, byte_off: i64, v: f32) {
    w_u32(buf, byte_off, zui_gfx.f32_to_le_bits(v));
}

fn w_u64(buf: [u64]~, byte_off: i64, v: u64) {
    w_u32(buf, byte_off, u32(v & 4294967295u64));
    w_u32(buf, byte_off + 4, u32((v >> 32u64) & 4294967295u64));
}

fn r_u32(buf: [u64]^, byte_off: i64) -> u32 {
    trust {
        let base = (buf[0].^&).cast.<u8>();
        let p = base.add(usize(byte_off));
        return u32(p.add(0usize).*)
            | (u32(p.add(1usize).*) << 8u32)
            | (u32(p.add(2usize).*) << 16u32)
            | (u32(p.add(3usize).*) << 24u32);
    }
}

fn r_u64(buf: [u64]^, byte_off: i64) -> u64 {
    let lo = u64(r_u32(buf, byte_off));
    let hi = u64(r_u32(buf, byte_off + 4));
    return lo | (hi << 32u64);
}

fn r_u8(buf: [u64]^, byte_off: i64) -> u8 {
    trust {
        let base = (buf[0].^&).cast.<u8>();
        return base.add(usize(byte_off)).*;
    }
}

fn copy_bytes_to_mapped(dst_mapped: c_handle, byte_off: usize, src: [u8]^) {
    if src.len() == 0 || dst_mapped == c_null() { return; }
    let dst_u64 = c_handle_to_u64(dst_mapped) +% u64(byte_off);
    let dst_h = u64_to_c_handle(dst_u64);
    trust {
        let _ = memcpy(dst_h, src[0].^&, usize(src.len()));
    }
}

fn copy_mapped_to_vec(src_mapped: c_handle, n: i64) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    if n <= 0 || src_mapped == c_null() { return out; }
    let _ = out.reserve(n);
    var i: i64 = 0;
    while i < n {
        out.push(0u8);
        i += 1;
    }
    let sl = out.as_mut_slice();
    trust {
        let src_p = (src_mapped.^&.cast.<u8^&>()).*;
        var k: i64 = 0;
        while k < n {
            sl[k] = src_p.add(usize(k)).*;
            k += 1;
        }
    }
    return out;
}

fn push_f32_le_vec(out: Vec<u8>~, v: f32) {
    let bits = zui_gfx.f32_to_le_bits(v);
    out.push(u8(bits & 255u32));
    out.push(u8((bits >> 8u32) & 255u32));
    out.push(u8((bits >> 16u32) & 255u32));
    out.push(u8((bits >> 24u32) & 255u32));
}

// ============================================================================
// Part 2: Verified Vulkan 1.3 Constants (Linux x86_64 vulkan_core.h)
// ============================================================================

pub fn vk_format_r8_unorm() -> u32 { return 9u32; }
pub fn vk_format_r8g8b8a8_unorm() -> u32 { return 37u32; }
fn vk_format_r32_uint() -> u32 { return 98u32; }
fn vk_format_r32_sfloat() -> u32 { return 100u32; }
fn vk_format_r32g32b32_sfloat() -> u32 { return 106u32; }
fn vk_format_r32g32b32a32_sfloat() -> u32 { return 109u32; }

pub fn vk_phys_dev_type_other() -> u32 { return 0u32; }
pub fn vk_phys_dev_type_integrated_gpu() -> u32 { return 1u32; }
pub fn vk_phys_dev_type_discrete_gpu() -> u32 { return 2u32; }
pub fn vk_phys_dev_type_virtual_gpu() -> u32 { return 3u32; }
pub fn vk_phys_dev_type_cpu() -> u32 { return 4u32; }

pub fn vk_make_api_version(major: u32, minor: u32, patch: u32) -> u32 {
    return ((major & 127u32) << 22u32) | ((minor & 1023u32) << 12u32) | (patch & 4095u32);
}

pub fn vk_api_major(ver: u32) -> u32 { return (ver >> 22u32) & 127u32; }
pub fn vk_api_minor(ver: u32) -> u32 { return (ver >> 12u32) & 1023u32; }
pub fn vk_api_patch(ver: u32) -> u32 { return ver & 4095u32; }

// ============================================================================
// Part 3: Vulkan C-ABI Dynamic Function Dispatch
//   - `VkZuiDeviceTable`: ONLY borrowed-device + in-pass recording calls.
//     NEVER loads vkCreateDevice, vkQueueSubmit, or vkCmdEndRenderPass!
//   - `VkHostTable`: Full host instance/device/queue/pass/submit calls.
// ============================================================================

fn call_get_instance_proc_addr(sym: c_handle, inst: c_handle, name: [u8]^) -> c_handle {
    if sym == c_null() { return c_null(); }
    let cs = make_cstr(name);
    let sl = cs.as_slice();
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u8^&) -> c_handle>()).*;
        return f(inst, sl[0].^&);
    }
}

fn call_get_device_proc_addr(sym: c_handle, dev: c_handle, name: [u8]^) -> c_handle {
    if sym == c_null() || dev == c_null() { return c_null(); }
    let cs = make_cstr(name);
    let sl = cs.as_slice();
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u8^&) -> c_handle>()).*;
        return f(dev, sl[0].^&);
    }
}

// Generic typed Vulkan call wrappers
fn vk_call_create_obj(sym: c_handle, dev: c_handle, info_buf: [u64]^, out_obj: u64~) -> i32 {
    if sym == c_null() { return -999; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64^&, c_handle, u64~&) -> i32>()).*;
        return f(dev, info_buf[0].^&, c_null(), out_obj.*.~&);
    }
}

fn vk_call_destroy_obj(sym: c_handle, dev: c_handle, obj: u64) {
    if sym == c_null() || obj == 0u64 { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, c_handle) -> ()>()).*;
        f(dev, obj, c_null());
    }
}

fn vk_call_get_mem_reqs(sym: c_handle, dev: c_handle, obj: u64, out_reqs: [u64]~) {
    if sym == c_null() { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, u64~&) -> ()>()).*;
        f(dev, obj, out_reqs[0].~&);
    }
}

fn vk_call_bind_mem(sym: c_handle, dev: c_handle, obj: u64, mem: u64, offset: u64) -> i32 {
    if sym == c_null() { return -999; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, u64, u64) -> i32>()).*;
        return f(dev, obj, mem, offset);
    }
}

fn vk_call_map_memory(sym: c_handle, dev: c_handle, mem: u64, off: u64, size: u64, out_ptr: c_handle~) -> i32 {
    if sym == c_null() { return -999; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, u64, u64, u32, c_handle~&) -> i32>()).*;
        return f(dev, mem, off, size, 0u32, out_ptr.*.~&);
    }
}

fn vk_call_unmap_memory(sym: c_handle, dev: c_handle, mem: u64) {
    if sym == c_null() || mem == 0u64 { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64) -> ()>()).*;
        f(dev, mem);
    }
}

fn vk_call_alloc_desc_sets(sym: c_handle, dev: c_handle, info: [u64]^, out_set: u64~) -> i32 {
    if sym == c_null() { return -999; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64^&, u64~&) -> i32>()).*;
        return f(dev, info[0].^&, out_set.*.~&);
    }
}

fn vk_call_update_desc_sets(sym: c_handle, dev: c_handle, count: u32, writes: [u64]^) {
    if sym == c_null() { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32, u64^&, u32, c_handle) -> ()>()).*;
        f(dev, count, writes[0].^&, 0u32, c_null());
    }
}

fn vk_call_create_graphics_pipeline(sym: c_handle, dev: c_handle, info: [u64]^, out_pipe: u64~) -> i32 {
    if sym == c_null() { return -999; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, u32, u64^&, c_handle, u64~&) -> i32>()).*;
        return f(dev, 0u64, 1u32, info[0].^&, c_null(), out_pipe.*.~&);
    }
}

fn vk_call_cmd_pipeline_barrier_img(
    sym: c_handle,
    cmd: c_handle,
    src_stage: u32,
    dst_stage: u32,
    barrier: [u64]^
) {
    if sym == c_null() { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32, u32, u32, u32, c_handle, u32, c_handle, u32, u64^&) -> ()>()).*;
        f(cmd, src_stage, dst_stage, 0u32, 0u32, c_null(), 0u32, c_null(), 1u32, barrier[0].^&);
    }
}

fn vk_call_cmd_copy_buf_to_img(
    sym: c_handle,
    cmd: c_handle,
    src_buf: u64,
    dst_img: u64,
    dst_layout: u32,
    region: [u64]^
) {
    if sym == c_null() { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, u64, u32, u32, u64^&) -> ()>()).*;
        f(cmd, src_buf, dst_img, dst_layout, 1u32, region[0].^&);
    }
}

fn vk_call_cmd_copy_img_to_buf(
    sym: c_handle,
    cmd: c_handle,
    src_img: u64,
    src_layout: u32,
    dst_buf: u64,
    region: [u64]^
) {
    if sym == c_null() { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, u32, u64, u32, u64^&) -> ()>()).*;
        f(cmd, src_img, src_layout, dst_buf, 1u32, region[0].^&);
    }
}

fn vk_call_cmd_bind_pipeline(sym: c_handle, cmd: c_handle, bind_point: u32, pipe: u64) {
    if sym == c_null() { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32, u64) -> ()>()).*;
        f(cmd, bind_point, pipe);
    }
}

fn vk_call_cmd_set_viewport(sym: c_handle, cmd: c_handle, vp: [u64]^) {
    if sym == c_null() { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32, u32, u64^&) -> ()>()).*;
        f(cmd, 0u32, 1u32, vp[0].^&);
    }
}

fn vk_call_cmd_set_scissor(sym: c_handle, cmd: c_handle, sc: [u64]^) {
    if sym == c_null() { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32, u32, u64^&) -> ()>()).*;
        f(cmd, 0u32, 1u32, sc[0].^&);
    }
}

fn vk_call_cmd_push_constants(sym: c_handle, cmd: c_handle, layout: u64, stages: u32, off: u32, size: u32, data: [u64]^) {
    if sym == c_null() { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, u32, u32, u32, u64^&) -> ()>()).*;
        f(cmd, layout, stages, off, size, data[0].^&);
    }
}

fn vk_call_cmd_bind_desc_set(sym: c_handle, cmd: c_handle, layout: u64, set_handle: u64) {
    if sym == c_null() { return; }
    var s: u64 = set_handle;
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32, u64, u32, u32, u64^&, u32, c_handle) -> ()>()).*;
        f(cmd, 0u32, layout, 0u32, 1u32, s.^&, 0u32, c_null());
    }
}

fn vk_call_cmd_bind_vertex_buf(sym: c_handle, cmd: c_handle, buf: u64, offset: u64) {
    if sym == c_null() { return; }
    var b: u64 = buf;
    var o: u64 = offset;
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32, u32, u64^&, u64^&) -> ()>()).*;
        f(cmd, 0u32, 1u32, b.^&, o.^&);
    }
}

fn vk_call_cmd_draw(sym: c_handle, cmd: c_handle, vert_cnt: u32, inst_cnt: u32, first_vert: u32, first_inst: u32) {
    if sym == c_null() { return; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u32, u32, u32, u32) -> ()>()).*;
        f(cmd, vert_cnt, inst_cnt, first_vert, first_inst);
    }
}

// Memory type selection helper matching VkPhysicalDeviceMemoryProperties (520B).
pub struct VkMemoryPropsRaw {
    pub words: [u64; 65],
}

impl VkMemoryPropsRaw {
    pub fn zero() -> VkMemoryPropsRaw {
        return VkMemoryPropsRaw { words: [0u64; 65] };
    }

    pub fn find_memory_type(self^, type_bits: u32, required_flags: u32) -> i32 {
        let count = r_u32(self.words[0..65]^, 0);
        var i: u32 = 0u32;
        while i < count && i < 32u32 {
            let bit = 1u32 << i;
            if (type_bits & bit) != 0u32 {
                // memoryTypes starts at offset 4; each VkMemoryType is 8B (propertyFlags@0, heapIndex@4)
                let prop_flags = r_u32(self.words[0..65]^, 4 + i64(i) * 8);
                if (prop_flags & required_flags) == required_flags {
                    return i32(i);
                }
            }
            i += 1u32;
        }
        return -1;
    }
}

// Narrow borrowed-device dispatch table for `ZuiVulkanRenderer`.
// By construction, NEVER loads device creation, queue submit, or render-pass begin/end functions!
pub struct VkZuiDeviceTable {
    pub p_create_buffer: c_handle,
    pub p_destroy_buffer: c_handle,
    pub p_get_buf_mem_reqs: c_handle,
    pub p_alloc_memory: c_handle,
    pub p_free_memory: c_handle,
    pub p_bind_buf_mem: c_handle,
    pub p_map_memory: c_handle,
    pub p_unmap_memory: c_handle,
    pub p_create_image: c_handle,
    pub p_destroy_image: c_handle,
    pub p_get_img_mem_reqs: c_handle,
    pub p_bind_img_mem: c_handle,
    pub p_create_image_view: c_handle,
    pub p_destroy_image_view: c_handle,
    pub p_create_sampler: c_handle,
    pub p_destroy_sampler: c_handle,
    pub p_create_shader_module: c_handle,
    pub p_destroy_shader_module: c_handle,
    pub p_create_desc_set_layout: c_handle,
    pub p_destroy_desc_set_layout: c_handle,
    pub p_create_desc_pool: c_handle,
    pub p_destroy_desc_pool: c_handle,
    pub p_alloc_desc_sets: c_handle,
    pub p_update_desc_sets: c_handle,
    pub p_create_pipeline_layout: c_handle,
    pub p_destroy_pipeline_layout: c_handle,
    pub p_create_graphics_pipelines: c_handle,
    pub p_destroy_pipeline: c_handle,
    pub p_cmd_pipeline_barrier: c_handle,
    pub p_cmd_copy_buf_to_img: c_handle,
    pub p_cmd_bind_pipeline: c_handle,
    pub p_cmd_set_viewport: c_handle,
    pub p_cmd_set_scissor: c_handle,
    pub p_cmd_push_constants: c_handle,
    pub p_cmd_bind_desc_sets: c_handle,
    pub p_cmd_bind_vertex_bufs: c_handle,
    pub p_cmd_draw: c_handle,
}

impl VkZuiDeviceTable {
    pub fn load(p_get_dev_proc: c_handle, dev: c_handle) -> VkZuiDeviceTable {
        return VkZuiDeviceTable {
            p_create_buffer: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateBuffer"),
            p_destroy_buffer: call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyBuffer"),
            p_get_buf_mem_reqs: call_get_device_proc_addr(p_get_dev_proc, dev, "vkGetBufferMemoryRequirements"),
            p_alloc_memory: call_get_device_proc_addr(p_get_dev_proc, dev, "vkAllocateMemory"),
            p_free_memory: call_get_device_proc_addr(p_get_dev_proc, dev, "vkFreeMemory"),
            p_bind_buf_mem: call_get_device_proc_addr(p_get_dev_proc, dev, "vkBindBufferMemory"),
            p_map_memory: call_get_device_proc_addr(p_get_dev_proc, dev, "vkMapMemory"),
            p_unmap_memory: call_get_device_proc_addr(p_get_dev_proc, dev, "vkUnmapMemory"),
            p_create_image: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateImage"),
            p_destroy_image: call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyImage"),
            p_get_img_mem_reqs: call_get_device_proc_addr(p_get_dev_proc, dev, "vkGetImageMemoryRequirements"),
            p_bind_img_mem: call_get_device_proc_addr(p_get_dev_proc, dev, "vkBindImageMemory"),
            p_create_image_view: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateImageView"),
            p_destroy_image_view: call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyImageView"),
            p_create_sampler: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateSampler"),
            p_destroy_sampler: call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroySampler"),
            p_create_shader_module: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateShaderModule"),
            p_destroy_shader_module: call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyShaderModule"),
            p_create_desc_set_layout: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateDescriptorSetLayout"),
            p_destroy_desc_set_layout: call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyDescriptorSetLayout"),
            p_create_desc_pool: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateDescriptorPool"),
            p_destroy_desc_pool: call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyDescriptorPool"),
            p_alloc_desc_sets: call_get_device_proc_addr(p_get_dev_proc, dev, "vkAllocateDescriptorSets"),
            p_update_desc_sets: call_get_device_proc_addr(p_get_dev_proc, dev, "vkUpdateDescriptorSets"),
            p_create_pipeline_layout: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreatePipelineLayout"),
            p_destroy_pipeline_layout: call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyPipelineLayout"),
            p_create_graphics_pipelines: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateGraphicsPipelines"),
            p_destroy_pipeline: call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyPipeline"),
            p_cmd_pipeline_barrier: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdPipelineBarrier"),
            p_cmd_copy_buf_to_img: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdCopyBufferToImage"),
            p_cmd_bind_pipeline: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdBindPipeline"),
            p_cmd_set_viewport: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdSetViewport"),
            p_cmd_set_scissor: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdSetScissor"),
            p_cmd_push_constants: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdPushConstants"),
            p_cmd_bind_desc_sets: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdBindDescriptorSets"),
            p_cmd_bind_vertex_bufs: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdBindVertexBuffers"),
            p_cmd_draw: call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdDraw"),
        };
    }

    pub fn is_valid(self^) -> bool {
        return self.p_create_buffer != c_null()
            && self.p_create_image != c_null()
            && self.p_create_shader_module != c_null()
            && self.p_create_graphics_pipelines != c_null()
            && self.p_cmd_bind_pipeline != c_null()
            && self.p_cmd_set_scissor != c_null()
            && self.p_cmd_draw != c_null();
    }
}

struct VkBufferAlloc {
    buf: u64,
    mem: u64,
    mapped: c_handle,
    size: u64,
}

impl VkBufferAlloc {
    fn empty() -> VkBufferAlloc {
        return VkBufferAlloc { buf: 0u64, mem: 0u64, mapped: c_null(), size: 0u64 };
    }
}

fn create_host_visible_buffer(
    dt: VkZuiDeviceTable^,
    dev: c_handle,
    mem_props: VkMemoryPropsRaw^,
    size: u64,
    usage: u32
) -> VkBufferAlloc {
    var bci: [u64; 7] = [0u64; 7]; // VkBufferCreateInfo = 56B
    w_u32(bci[0..7]~, 0, 12u32);   // VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO
    w_u64(bci[0..7]~, 24, size);
    w_u32(bci[0..7]~, 32, usage);
    w_u32(bci[0..7]~, 36, 0u32);   // VK_SHARING_MODE_EXCLUSIVE

    var buf: u64 = 0u64;
    if vk_call_create_obj(dt.p_create_buffer, dev, bci[0..7]^, buf~) != 0 {
        return VkBufferAlloc.empty();
    }

    var reqs: [u64; 3] = [0u64; 3]; // VkMemoryRequirements = 24B
    vk_call_get_mem_reqs(dt.p_get_buf_mem_reqs, dev, buf, reqs[0..3]~);
    let alloc_size = r_u64(reqs[0..3]^, 0);
    let type_bits = r_u32(reqs[0..3]^, 16);
    // HOST_VISIBLE (2) | HOST_COHERENT (4) = 6
    let mem_idx = mem_props.find_memory_type(type_bits, 6u32);
    if mem_idx < 0 {
        vk_call_destroy_obj(dt.p_destroy_buffer, dev, buf);
        return VkBufferAlloc.empty();
    }

    var mai: [u64; 4] = [0u64; 4]; // VkMemoryAllocateInfo = 32B
    w_u32(mai[0..4]~, 0, 5u32);    // VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO
    w_u64(mai[0..4]~, 16, alloc_size);
    w_u32(mai[0..4]~, 24, u32(mem_idx));

    var mem: u64 = 0u64;
    if vk_call_create_obj(dt.p_alloc_memory, dev, mai[0..4]^, mem~) != 0 {
        vk_call_destroy_obj(dt.p_destroy_buffer, dev, buf);
        return VkBufferAlloc.empty();
    }

    if vk_call_bind_mem(dt.p_bind_buf_mem, dev, buf, mem, 0u64) != 0 {
        vk_call_destroy_obj(dt.p_free_memory, dev, mem);
        vk_call_destroy_obj(dt.p_destroy_buffer, dev, buf);
        return VkBufferAlloc.empty();
    }

    var mapped: c_handle = c_null();
    if vk_call_map_memory(dt.p_map_memory, dev, mem, 0u64, alloc_size, mapped~) != 0 {
        vk_call_destroy_obj(dt.p_free_memory, dev, mem);
        vk_call_destroy_obj(dt.p_destroy_buffer, dev, buf);
        return VkBufferAlloc.empty();
    }

    return VkBufferAlloc { buf: buf, mem: mem, mapped: mapped, size: size };
}

fn destroy_buffer_alloc(dt: VkZuiDeviceTable^, dev: c_handle, a: VkBufferAlloc~) {
    if a.mapped != c_null() && a.mem != 0u64 {
        vk_call_unmap_memory(dt.p_unmap_memory, dev, a.mem);
        a.mapped = c_null();
    }
    if a.buf != 0u64 {
        vk_call_destroy_obj(dt.p_destroy_buffer, dev, a.buf);
        a.buf = 0u64;
    }
    if a.mem != 0u64 {
        vk_call_destroy_obj(dt.p_free_memory, dev, a.mem);
        a.mem = 0u64;
    }
}

fn create_shader_module_from_file(dt: VkZuiDeviceTable^, dev: c_handle, path: [u8]^) -> u64 {
    let spv = fs.read_to_bytes(path) match {
        .ok(b) => { b }
        .err(_) => { return 0u64; }
    };
    if spv.len() < 20 || (spv.len() % 4) != 0 {
        return 0u64;
    }
    let sl = spv.as_slice();
    // Verify SPIR-V magic number 0x07230203
    if zui_gfx.read_packed_u32_le(sl, 0) != 119734787u32 {
        return 0u64;
    }
    var smci: [u64; 5] = [0u64; 5]; // VkShaderModuleCreateInfo = 40B
    w_u32(smci[0..5]~, 0, 16u32);   // VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO
    w_u64(smci[0..5]~, 24, u64(sl.len()));
    w_u64(smci[0..5]~, 32, u8_buf_addr(sl));
    var module: u64 = 0u64;
    if vk_call_create_obj(dt.p_create_shader_module, dev, smci[0..5]^, module~) != 0 {
        return 0u64;
    }
    return module;
}

// ============================================================================
// Part 4: Exact Renderer-Scoped Lease & Three-State R8_UNORM Prepared Glyph Atlas
//   Strictly separates CPU packing (`CpuOnly`), unsubmitted/in-flight pre-pass
//   uploads (`PendingUpload`, owned by one exact `GpuFrameLease`), and fence-
//   completed device visibility (`GpuCommitted`, globally readable by all frames).
// ============================================================================

pub struct GpuFrameLease {
    pub renderer_id: u64,
    pub device_id: u64,
    pub ticket_id: u64,
    pub generation: u64,
    pub slot_index: i64,
}

impl GpuFrameLease {
    pub fn empty() -> GpuFrameLease {
        return GpuFrameLease {
            renderer_id: 0u64,
            device_id: 0u64,
            ticket_id: 0u64,
            generation: 0u64,
            slot_index: -1,
        };
    }

    pub fn is_valid(self^) -> bool {
        return self.renderer_id != 0u64
            && self.device_id != 0u64
            && self.ticket_id != 0u64
            && self.generation != 0u64
            && self.slot_index >= 0;
    }

    pub fn eq(self^, other: GpuFrameLease) -> bool {
        return self.renderer_id == other.renderer_id
            && self.device_id == other.device_id
            && self.ticket_id == other.ticket_id
            && self.generation == other.generation
            && self.slot_index == other.slot_index;
    }
}

pub enum GlyphGpuState {
    CpuOnly,
    PendingUpload,
    GpuCommitted,
}

pub fn glyph_gpu_state_eq(a: GlyphGpuState, b: GlyphGpuState) -> bool {
    return a match {
        GlyphGpuState.CpuOnly => {
            b match {
                GlyphGpuState.CpuOnly => { true }
                _ => { false }
            }
        }
        GlyphGpuState.PendingUpload => {
            b match {
                GlyphGpuState.PendingUpload => { true }
                _ => { false }
            }
        }
        GlyphGpuState.GpuCommitted => {
            b match {
                GlyphGpuState.GpuCommitted => { true }
                _ => { false }
            }
        }
    };
}

pub struct AtlasGlyphEntry {
    pub font: zui_abi.FontFaceId,
    pub glyph_id: u32,
    pub pixel_size_q4: u32,
    pub x: i64,
    pub y: i64,
    pub w: i64,
    pub h: i64,
    pub bearing_x: i64,
    pub bearing_y: i64,
    pub u0: f32,
    pub v0: f32,
    pub u1: f32,
    pub v1: f32,
    pub cpu_packed: bool,
    pub cpu_gen: u64,
    pub gpu_state: GlyphGpuState,
    pub owner_renderer_id: u64,
    pub owner_device_id: u64,
    pub owner_ticket_id: u64,
    pub owner_generation: u64,
    pub owner_slot: i64,
}

impl AtlasGlyphEntry {
    pub fn matches_owner(self^, lease: GpuFrameLease) -> bool {
        return lease.is_valid()
            && self.owner_renderer_id == lease.renderer_id
            && self.owner_device_id == lease.device_id
            && self.owner_ticket_id == lease.ticket_id
            && self.owner_generation == lease.generation
            && self.owner_slot == lease.slot_index;
    }
}

pub struct GlyphAtlasCpu {
    pub width: i64,
    pub height: i64,
    pub pixels: Vec<u8>,
    pub entries: Vec<AtlasGlyphEntry>,
    pub cursor_x: i64,
    pub cursor_y: i64,
    pub row_height: i64,
    pub dirty: bool,
    pub generation: u64,
}

impl GlyphAtlasCpu {
    pub fn new(width: i64, height: i64) -> GlyphAtlasCpu {
        let n = width * height;
        var px: Vec<u8> = Vec.new();
        let _ = px.reserve(n);
        var i: i64 = 0;
        while i < n {
            px.push(0u8);
            i += 1;
        }
        return GlyphAtlasCpu {
            width: width,
            height: height,
            pixels: px,
            entries: Vec.new(),
            cursor_x: 2,
            cursor_y: 2,
            row_height: 0,
            dirty: false,
            generation: 0u64,
        };
    }

    pub fn find_glyph(self^, font: zui_abi.FontFaceId, glyph_id: u32, pixel_size_q4: u32) -> i64 {
        let es = self.entries.as_slice();
        var i: i64 = 0;
        while i < es.len() {
            if zui_abi.glyph_raster_key_eq(
                es[i].font, es[i].glyph_id, es[i].pixel_size_q4,
                font, glyph_id, pixel_size_q4
            ) {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    // Returns entry index ONLY when the glyph's upload fence has completed (`GpuCommitted`).
    pub fn find_committed_gpu_glyph(self^, font: zui_abi.FontFaceId, glyph_id: u32, pixel_size_q4: u32) -> i64 {
        let es = self.entries.as_slice();
        var i: i64 = 0;
        while i < es.len() {
            if zui_abi.glyph_raster_key_eq(
                es[i].font, es[i].glyph_id, es[i].pixel_size_q4,
                font, glyph_id, pixel_size_q4
            ) && glyph_gpu_state_eq(es[i].gpu_state, GlyphGpuState.GpuCommitted)
            {
                return i;
            }
            i += 1;
        }
        return -1;
    }

    // Returns entry index when globally `GpuCommitted` OR `PendingUpload` owned by the exact same `lease`.
    // NEVER exposes another frame's unsubmitted/in-flight `PendingUpload` glyph or a different pixel size!
    pub fn find_gpu_ready_for_lease(
        self^,
        font: zui_abi.FontFaceId,
        glyph_id: u32,
        pixel_size_q4: u32,
        lease: GpuFrameLease
    ) -> i64 {
        let es = self.entries.as_slice();
        var i: i64 = 0;
        while i < es.len() {
            if zui_abi.glyph_raster_key_eq(
                es[i].font, es[i].glyph_id, es[i].pixel_size_q4,
                font, glyph_id, pixel_size_q4
            ) {
                if glyph_gpu_state_eq(es[i].gpu_state, GlyphGpuState.GpuCommitted) {
                    return i;
                }
                if glyph_gpu_state_eq(es[i].gpu_state, GlyphGpuState.PendingUpload)
                    && es[i].matches_owner(lease)
                {
                    return i;
                }
                return -1;
            }
            i += 1;
        }
        return -1;
    }

    pub fn has_cpu_only_entries(self^) -> bool {
        let es = self.entries.as_slice();
        var i: i64 = 0;
        while i < es.len() {
            if glyph_gpu_state_eq(es[i].gpu_state, GlyphGpuState.CpuOnly) {
                return true;
            }
            i += 1;
        }
        return false;
    }

    // Transitions all `CpuOnly` glyphs -> `PendingUpload` owned strictly by `lease`.
    pub fn mark_cpu_only_as_pending_upload(self~, lease: GpuFrameLease) -> i64 {
        if !lease.is_valid() {
            return 0;
        }
        let es = self.entries.as_mut_slice();
        var marked: i64 = 0;
        var i: i64 = 0;
        while i < es.len() {
            if glyph_gpu_state_eq(es[i].gpu_state, GlyphGpuState.CpuOnly) {
                es[i].gpu_state = GlyphGpuState.PendingUpload;
                es[i].owner_renderer_id = lease.renderer_id;
                es[i].owner_device_id = lease.device_id;
                es[i].owner_ticket_id = lease.ticket_id;
                es[i].owner_generation = lease.generation;
                es[i].owner_slot = lease.slot_index;
                marked += 1;
            }
            i += 1;
        }
        self.dirty = false;
        return marked;
    }

    // Transitions ONLY `PendingUpload` glyphs owned by `lease` -> `GpuCommitted` on host fence completion.
    pub fn commit_pending_upload_for_lease(self~, lease: GpuFrameLease) -> i64 {
        if !lease.is_valid() {
            return 0;
        }
        let es = self.entries.as_mut_slice();
        var committed: i64 = 0;
        var i: i64 = 0;
        while i < es.len() {
            if glyph_gpu_state_eq(es[i].gpu_state, GlyphGpuState.PendingUpload)
                && es[i].matches_owner(lease)
            {
                es[i].gpu_state = GlyphGpuState.GpuCommitted;
                es[i].owner_renderer_id = 0u64;
                es[i].owner_device_id = 0u64;
                es[i].owner_ticket_id = 0u64;
                es[i].owner_generation = 0u64;
                es[i].owner_slot = -1;
                committed += 1;
            }
            i += 1;
        }
        return committed;
    }

    // Reverts ONLY `PendingUpload` glyphs owned by cancelled/failed `lease` -> `CpuOnly`.
    pub fn revert_pending_upload_for_lease(self~, lease: GpuFrameLease) -> i64 {
        if !lease.is_valid() {
            return 0;
        }
        let es = self.entries.as_mut_slice();
        var reverted: i64 = 0;
        var i: i64 = 0;
        while i < es.len() {
            if glyph_gpu_state_eq(es[i].gpu_state, GlyphGpuState.PendingUpload)
                && es[i].matches_owner(lease)
            {
                es[i].gpu_state = GlyphGpuState.CpuOnly;
                es[i].owner_renderer_id = 0u64;
                es[i].owner_device_id = 0u64;
                es[i].owner_ticket_id = 0u64;
                es[i].owner_generation = 0u64;
                es[i].owner_slot = -1;
                reverted += 1;
            }
            i += 1;
        }
        if reverted > 0 {
            self.dirty = true;
        }
        return reverted;
    }

    pub fn insert_mask(self~, mask: zui_abi.GlyphMask^) -> bool {
        if mask.pixel_size_q4 == 0u32 || mask.width <= 0 || mask.height <= 0 || mask.pixels.len() < mask.width * mask.height {
            return false;
        }
        if self.find_glyph(mask.font, mask.glyph_id, mask.pixel_size_q4) >= 0 {
            return true;
        }
        let pad: i64 = 2;
        if self.cursor_x + mask.width + pad > self.width {
            self.cursor_x = pad;
            self.cursor_y += self.row_height + pad;
            self.row_height = 0;
        }
        if self.cursor_y + mask.height + pad > self.height {
            return false;
        }
        let gx = self.cursor_x;
        let gy = self.cursor_y;
        let src = mask.pixels.as_slice();
        let dst = self.pixels.as_mut_slice();
        var r: i64 = 0;
        while r < mask.height {
            var c: i64 = 0;
            while c < mask.width {
                dst[(gy + r) * self.width + (gx + c)] = src[r * mask.width + c];
                c += 1;
            }
            r += 1;
        }
        self.cursor_x += mask.width + pad;
        if mask.height > self.row_height {
            self.row_height = mask.height;
        }
        let inv_w = 1.0f32 / f32(self.width);
        let inv_h = 1.0f32 / f32(self.height);
        self.generation += 1u64;
        self.entries.push(AtlasGlyphEntry {
            font: mask.font,
            glyph_id: mask.glyph_id,
            pixel_size_q4: mask.pixel_size_q4,
            x: gx,
            y: gy,
            w: mask.width,
            h: mask.height,
            bearing_x: mask.bearing_x,
            bearing_y: mask.bearing_y,
            u0: f32(gx) * inv_w,
            v0: f32(gy) * inv_h,
            u1: f32(gx + mask.width) * inv_w,
            v1: f32(gy + mask.height) * inv_h,
            cpu_packed: true,
            cpu_gen: self.generation,
            gpu_state: GlyphGpuState.CpuOnly,
            owner_renderer_id: 0u64,
            owner_device_id: 0u64,
            owner_ticket_id: 0u64,
            owner_generation: 0u64,
            owner_slot: -1,
        });
        self.dirty = true;
        return true;
    }
}

fn vk_dlopen(name: [u8]^) -> c_handle {
    let cs = make_cstr(name);
    let sl = cs.as_slice();
    var h = c_null();
    trust { h = dlopen(sl[0].^&, 1); }
    return h;
}

fn vk_dlsym(lib: c_handle, name: [u8]^) -> c_handle {
    if lib == c_null() { return c_null(); }
    let cs = make_cstr(name);
    let sl = cs.as_slice();
    var s = c_null();
    trust { s = dlsym(lib, sl[0].^&); }
    return s;
}

// Loads real Linux FreeType + HarfBuzz when present so prepared GPU glyph atlases use
// real anti-aliased outlines (with automatic fallback to zui_text procedural masks if absent).
pub fn create_linux_font_registry() -> zui_text.FontRegistry {
    let ft_dl = vk_dlopen("libfreetype.so.6");
    let hb_dl = vk_dlopen("libharfbuzz.so.0");
    let close_cs = make_cstr("dlclose");
    let close_sl = close_cs.as_slice();
    var sym_close = c_null();
    trust { sym_close = dlsym(c_null(), close_sl[0].^&); }

    let tbl = zui_text.NativeFontLibTable {
        ft_dl: ft_dl,
        hb_dl: hb_dl,
        sym_close_lib: sym_close,
        sym_ft_init: vk_dlsym(ft_dl, "FT_Init_FreeType"),
        sym_ft_done: vk_dlsym(ft_dl, "FT_Done_FreeType"),
        sym_ft_new_face: vk_dlsym(ft_dl, "FT_New_Face"),
        sym_ft_done_face: vk_dlsym(ft_dl, "FT_Done_Face"),
        sym_ft_set_pixel_sizes: vk_dlsym(ft_dl, "FT_Set_Pixel_Sizes"),
        sym_ft_get_char_index: vk_dlsym(ft_dl, "FT_Get_Char_Index"),
        sym_ft_load_glyph: vk_dlsym(ft_dl, "FT_Load_Glyph"),
        sym_ft_get_kerning: vk_dlsym(ft_dl, "FT_Get_Kerning"),
        sym_hb_ft_font_create: vk_dlsym(hb_dl, "hb_ft_font_create_referenced"),
        sym_hb_font_destroy: vk_dlsym(hb_dl, "hb_font_destroy"),
        sym_hb_buf_create: vk_dlsym(hb_dl, "hb_buffer_create"),
        sym_hb_buf_destroy: vk_dlsym(hb_dl, "hb_buffer_destroy"),
        sym_hb_buf_add_utf8: vk_dlsym(hb_dl, "hb_buffer_add_utf8"),
        sym_hb_buf_guess: vk_dlsym(hb_dl, "hb_buffer_guess_segment_properties"),
        sym_hb_buf_set_dir: vk_dlsym(hb_dl, "hb_buffer_set_direction"),
        sym_hb_shape: vk_dlsym(hb_dl, "hb_shape"),
        sym_hb_get_infos: vk_dlsym(hb_dl, "hb_buffer_get_glyph_infos"),
        sym_hb_get_pos: vk_dlsym(hb_dl, "hb_buffer_get_glyph_positions"),
    };

    var reg = zui_text.FontRegistry.with_native_libs(true, tbl);
    let f0 = "/usr/share/fonts/truetype/dejavu/DejaVuSans-Bold.ttf";
    if fs.exists(f0) {
        let _ = reg.register_font_file("DejaVu Sans", f0, 700u16, false);
    }
    let f1 = "/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf";
    if fs.exists(f1) {
        let _ = reg.register_font_file("DejaVu Sans", f1, 400u16, false);
    }
    let f2 = "/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc";
    if fs.exists(f2) {
        let _ = reg.register_font_file("WenQuanYi Zen Hei", f2, 400u16, false);
    }
    return reg;
}

// Helper to append real shaped & rasterized text glyphs + masks into a `zui_2d.DrawList`
// using the effective physical raster pixel size (`font_size * raster_scale`).
pub fn append_shaped_text_to_draw_list_scaled(
    dl: zui_2d.DrawList~,
    fonts: zui_text.FontRegistry~,
    text: [u8]^,
    origin_x: f64,
    origin_y: f64,
    font_size: f64,
    raster_scale: f64,
    color: zui_abi.LinearRgba
) {
    let provider = zui_text.UnicodeProvider.builtin();
    var style = zui_abi.TextStyle.default_body();
    style.font_size = font_size;
    style.line_height = font_size * 1.3;
    style.color = color;
    let para = zui_text.layout_paragraph(
        text, 1u64, style, 1000.0, zui_abi.TextDirection.Ltr, fonts, provider^
    );
    let gs = para.glyphs.as_slice();
    if gs.len() == 0 { return; }

    let eff_scale = if raster_scale > 0.0 { raster_scale } else { 1.0 };
    let raster_px = font_size * eff_scale;
    let mask_px_q4 = zui_abi.quantize_glyph_pixel_size_q4(raster_px);

    var placed: Vec<zui_abi.PlacedGlyph> = Vec.new();
    var i: i64 = 0;
    while i < gs.len() {
        let g = gs[i];
        placed.push(g);
        if dl.find_mask_index(g.font, g.glyph_id, mask_px_q4) < 0 {
            let mask = fonts.rasterize_glyph(g.font, g.glyph_id, g.codepoint, raster_px);
            if mask.width > 0 && mask.height > 0 {
                let _ = dl.push_mask(mask);
            }
        }
        i += 1;
    }
    dl.append_glyph_run(zui_abi.PointF.new(origin_x, origin_y), placed.as_slice(), color);
}

// Helper to append real shaped & rasterized text glyphs + masks into a `zui_2d.DrawList` at 1.0x raster scale.
pub fn append_shaped_text_to_draw_list(
    dl: zui_2d.DrawList~,
    fonts: zui_text.FontRegistry~,
    text: [u8]^,
    origin_x: f64,
    origin_y: f64,
    font_size: f64,
    color: zui_abi.LinearRgba
) {
    append_shaped_text_to_draw_list_scaled(dl, fonts, text, origin_x, origin_y, font_size, 1.0, color);
}

// Shared DrawList physical-size glyph preparation helper for Vulkan hosts:
// Walks `list.ops` (honoring `surface_scale` and nested `PushTransform`s), collects exact
// `(font, glyph_id, pixel_size_q4)` demands via `zui_2d.collect_glyph_raster_demands`,
// rasterizes via `zui_text.rasterize_glyph_demands`, and appends deduplicated masks into `list`
// before calling `prepare_frame_before_pass`.
pub fn prepare_draw_list_glyphs(
    list: zui_2d.DrawList~,
    surface_scale: f64,
    fonts: zui_text.FontRegistry~,
    raster_cache: zui_text.GlyphRasterCache~,
) -> i64 {
    let demands = zui_2d.collect_glyph_raster_demands(list.*^, surface_scale);
    if demands.len() == 0 {
        return 0;
    }
    let masks = zui_text.rasterize_glyph_demands(demands.as_slice(), fonts, raster_cache);
    list.append_masks(masks.as_slice());
    return masks.len();
}

// ============================================================================
// Part 5: `ZuiVulkanRenderer` — Borrowed-Device / Borrowed-Pass UI Renderer
//   NEVER owns VkDevice, window, event loop, vkQueueSubmit, or vkCmdEndRenderPass!
//   Consumes single-authority `zui_gfx.PreparedGpuBatches` (ZERO duplicate DrawList traversal!).
// ============================================================================

pub struct PreparedGpuFrame {
    pub valid: bool,
    pub status: zui_gfx.GpuPrepareStatus,
    pub lease: GpuFrameLease,
    pub slot_index: i64,
    pub ticket_id: u64,
    pub batches: Vec<zui_gfx.GpuBatchSlice>,
    pub rect_instance_count: u32,
    pub glyph_instance_count: u32,
    pub gpu_ready_glyphs: u32,
    pub culled_ops: i64,
    pub prepass_uploads_this_frame: u64,
    pub degraded_missing_glyphs: u64,
}

impl PreparedGpuFrame {
    pub fn failed(status: zui_gfx.GpuPrepareStatus) -> PreparedGpuFrame {
        return PreparedGpuFrame {
            valid: false,
            status: status,
            lease: GpuFrameLease.empty(),
            slot_index: -1,
            ticket_id: 0u64,
            batches: Vec.new(),
            rect_instance_count: 0u32,
            glyph_instance_count: 0u32,
            gpu_ready_glyphs: 0u32,
            culled_ops: 0,
            prepass_uploads_this_frame: 0u64,
            degraded_missing_glyphs: 0u64,
        };
    }

    pub fn empty() -> PreparedGpuFrame {
        return PreparedGpuFrame.failed(zui_gfx.GpuPrepareStatus.InvalidState);
    }
}

struct UploadRingSlot {
    // 0 = Free, 1 = Reserved/Prepared (CPU written, awaiting host submit), 2 = InFlight (submitted, awaiting fence)
    state: u32,
    renderer_id: u64,
    device_id: u64,
    ticket_id: u64,
    lease_gen: u64,
    holds_atlas_staging: bool,
    rect_buf: VkBufferAlloc,
    glyph_buf: VkBufferAlloc,
}

impl UploadRingSlot {
    fn empty() -> UploadRingSlot {
        return UploadRingSlot {
            state: 0u32,
            renderer_id: 0u64,
            device_id: 0u64,
            ticket_id: 0u64,
            lease_gen: 0u64,
            holds_atlas_staging: false,
            rect_buf: VkBufferAlloc.empty(),
            glyph_buf: VkBufferAlloc.empty(),
        };
    }
}

pub enum RendererDestroyStatus {
    Destroyed,
    BusyInFlightDeferred,
    DestroyedAfterDeviceIdle,
    DestroyedOnDeviceLost,
    AlreadyDestroyed,
}

pub fn renderer_destroy_status_tag(s: RendererDestroyStatus) -> u32 {
    s match {
        RendererDestroyStatus.Destroyed => { return 1u32; }
        RendererDestroyStatus.BusyInFlightDeferred => { return 2u32; }
        RendererDestroyStatus.DestroyedAfterDeviceIdle => { return 3u32; }
        RendererDestroyStatus.DestroyedOnDeviceLost => { return 4u32; }
        RendererDestroyStatus.AlreadyDestroyed => { return 5u32; }
    };
}

pub fn renderer_destroy_status_eq(a: RendererDestroyStatus, b: RendererDestroyStatus) -> bool {
    return renderer_destroy_status_tag(a) == renderer_destroy_status_tag(b);
}

pub struct ZuiVulkanRenderer {
    pub initialized: bool,
    pub color_format: u32,
    pub renderer_id: u64,
    pub device_id: u64,
    // Borrowed host handles (NEVER destroyed or submitted by ZUI!)
    borrowed_device: c_handle,
    borrowed_render_pass: u64,
    dt: VkZuiDeviceTable,
    mem_props: VkMemoryPropsRaw,

    // ZUI-owned pipelines & descriptor resources
    rect_pipeline_layout: u64,
    rect_pipeline: u64,
    glyph_desc_set_layout: u64,
    glyph_desc_pool: u64,
    glyph_desc_set: u64,
    glyph_pipeline_layout: u64,
    glyph_pipeline: u64,

    // ZUI-owned R8_UNORM glyph atlas image + shared staging buffer with in-flight lock
    atlas_cpu: GlyphAtlasCpu,
    atlas_image: u64,
    atlas_mem: u64,
    atlas_view: u64,
    atlas_sampler: u64,
    atlas_staging: VkBufferAlloc,
    atlas_gpu_committed: bool,
    atlas_staging_in_flight: bool,
    atlas_staging_owner_lease: GpuFrameLease,

    // Triple-buffered lease-owned GPU instance upload slots (strictly separated reserved/submitted/completed/reclaimed)
    slots: Vec<UploadRingSlot>,
    next_lease_gen: u64,
    pub max_rect_instances_per_slot: u64,
    pub max_glyph_instances_per_slot: u64,
    device_idle_failed: bool,
    pub destroy_skipped_in_flight: bool,
    pub destroy_deferred: bool,
    pub destroyed_gpu_resources: bool,
    pub device_lost_teardown: bool,

    // Verifiable invariant & timing telemetry
    pub cold_pipeline_create_us: u64,
    pub pipelines_created_count: u64,
    pub pipeline_cache_hits: u64,
    pub prepass_uploads_count: u64,
    pub in_pass_uploads_count: u64,
    pub degraded_missing_glyphs_total: u64,
    pub zui_devices_created: u64,
    pub zui_queues_submitted: u64,
    pub zui_render_passes_ended: u64,
    pub total_batches_recorded: u64,
    pub total_instances_drawn: u64,
    pub submitted_frames: u64,
    pub completed_frames: u64,
    pub reclaimed_slots: u64,
    pub cancelled_frames: u64,
    pub submit_failed_frames: u64,
}

fn build_rect_sdf_pipeline(
    dt: VkZuiDeviceTable^,
    dev: c_handle,
    render_pass: u64,
    shader_dir: [u8]^,
    out_layout: u64~,
    out_pipe: u64~
) -> bool {
    // 1. Verify packed CPU layout matches `zui_gfx.manifest_rect_sdf()` before building pipeline!
    let manifest = zui_gfx.manifest_rect_sdf();
    let ok_manifest = zui_gfx.verify_packed_layout_against_manifest(
        zui_gfx.VertexLayoutKind.RectInstanceV1, manifest^
    ) match {
        .ok(_) => { true }
        .err(_) => { false }
    };
    if !ok_manifest { return false; }

    let vs_mod = create_shader_module_from_file(dt, dev, join_path(shader_dir, "zui_rect_sdf.vert.spv").as_slice());
    let fs_mod = create_shader_module_from_file(dt, dev, join_path(shader_dir, "zui_rect_sdf.frag.spv").as_slice());
    if vs_mod == 0u64 || fs_mod == 0u64 {
        vk_call_destroy_obj(dt.p_destroy_shader_module, dev, vs_mod);
        vk_call_destroy_obj(dt.p_destroy_shader_module, dev, fs_mod);
        return false;
    }

    // Push constant range: 16 bytes (vec2 viewport_px + vec2 _pad), VERTEX | FRAGMENT (17)
    var pcr: [u64; 2] = [0u64; 2]; // VkPushConstantRange = 12B
    w_u32(pcr[0..2]~, 0, 17u32);
    w_u32(pcr[0..2]~, 4, 0u32);
    w_u32(pcr[0..2]~, 8, 16u32);

    var plci: [u64; 6] = [0u64; 6]; // VkPipelineLayoutCreateInfo = 48B
    w_u32(plci[0..6]~, 0, 30u32);   // VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO
    w_u32(plci[0..6]~, 32, 1u32);   // pushConstantRangeCount = 1
    w_u64(plci[0..6]~, 40, u64_buf_addr(pcr[0..2]^));

    var layout: u64 = 0u64;
    if vk_call_create_obj(dt.p_create_pipeline_layout, dev, plci[0..6]^, layout~) != 0 {
        vk_call_destroy_obj(dt.p_destroy_shader_module, dev, vs_mod);
        vk_call_destroy_obj(dt.p_destroy_shader_module, dev, fs_mod);
        return false;
    }

    let entry_main = make_cstr("main");
    let entry_addr = u8_buf_addr(entry_main.as_slice());

    // 2 shader stages (each 48B = 96B total)
    var stages: [u64; 12] = [0u64; 12];
    // stage 0: vertex
    w_u32(stages[0..12]~, 0, 18u32);  // VK_STRUCTURE_TYPE_PIPELINE_SHADER_STAGE_CREATE_INFO
    w_u32(stages[0..12]~, 20, 1u32);  // VK_SHADER_STAGE_VERTEX_BIT
    w_u64(stages[0..12]~, 24, vs_mod);
    w_u64(stages[0..12]~, 32, entry_addr);
    // stage 1: fragment
    w_u32(stages[0..12]~, 48, 18u32);
    w_u32(stages[0..12]~, 68, 16u32); // VK_SHADER_STAGE_FRAGMENT_BIT
    w_u64(stages[0..12]~, 72, fs_mod);
    w_u64(stages[0..12]~, 80, entry_addr);

    // Vertex binding 0: stride = 64B, VK_VERTEX_INPUT_RATE_INSTANCE (1)
    var vbind: [u64; 2] = [0u64; 2]; // 12B
    w_u32(vbind[0..2]~, 0, 0u32);
    w_u32(vbind[0..2]~, 4, zui_gfx.gpu_rect_instance_stride());
    w_u32(vbind[0..2]~, 8, 1u32);

    // 5 vertex attributes matching `manifest_rect_sdf()` EXACTLY (5 * 16B = 80B = 10 u64s)
    var vattrs: [u64; 10] = [0u64; 10];
    // loc 0: bounds vec4 @ 0
    w_u32(vattrs[0..10]~, 0, 0u32); w_u32(vattrs[0..10]~, 4, 0u32); w_u32(vattrs[0..10]~, 8, vk_format_r32g32b32a32_sfloat()); w_u32(vattrs[0..10]~, 12, 0u32);
    // loc 1: radii vec4 @ 16
    w_u32(vattrs[0..10]~, 16, 1u32); w_u32(vattrs[0..10]~, 20, 0u32); w_u32(vattrs[0..10]~, 24, vk_format_r32g32b32a32_sfloat()); w_u32(vattrs[0..10]~, 28, 16u32);
    // loc 2: color vec4 @ 32
    w_u32(vattrs[0..10]~, 32, 2u32); w_u32(vattrs[0..10]~, 36, 0u32); w_u32(vattrs[0..10]~, 40, vk_format_r32g32b32a32_sfloat()); w_u32(vattrs[0..10]~, 44, 32u32);
    // loc 3: stroke_width float @ 48
    w_u32(vattrs[0..10]~, 48, 3u32); w_u32(vattrs[0..10]~, 52, 0u32); w_u32(vattrs[0..10]~, 56, vk_format_r32_sfloat()); w_u32(vattrs[0..10]~, 60, 48u32);
    // loc 4: flags uint @ 52
    w_u32(vattrs[0..10]~, 64, 4u32); w_u32(vattrs[0..10]~, 68, 0u32); w_u32(vattrs[0..10]~, 72, vk_format_r32_uint()); w_u32(vattrs[0..10]~, 76, 52u32);

    var vi: [u64; 6] = [0u64; 6]; // VkPipelineVertexInputStateCreateInfo = 48B
    w_u32(vi[0..6]~, 0, 19u32);
    w_u32(vi[0..6]~, 20, 1u32);
    w_u64(vi[0..6]~, 24, u64_buf_addr(vbind[0..2]^));
    w_u32(vi[0..6]~, 32, 5u32);
    w_u64(vi[0..6]~, 40, u64_buf_addr(vattrs[0..10]^));

    var ia: [u64; 4] = [0u64; 4]; // VkPipelineInputAssemblyStateCreateInfo = 32B
    w_u32(ia[0..4]~, 0, 20u32);
    w_u32(ia[0..4]~, 20, 3u32);   // VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST

    var vp_st: [u64; 6] = [0u64; 6]; // VkPipelineViewportStateCreateInfo = 48B
    w_u32(vp_st[0..6]~, 0, 22u32);
    w_u32(vp_st[0..6]~, 20, 1u32); // viewportCount = 1 (dynamic)
    w_u32(vp_st[0..6]~, 32, 1u32); // scissorCount = 1 (dynamic)

    var rast: [u64; 8] = [0u64; 8]; // VkPipelineRasterizationStateCreateInfo = 64B
    w_u32(rast[0..8]~, 0, 23u32);
    w_u32(rast[0..8]~, 28, 0u32);   // VK_POLYGON_MODE_FILL
    w_u32(rast[0..8]~, 32, 0u32);   // VK_CULL_MODE_NONE
    w_u32(rast[0..8]~, 36, 1u32);   // VK_FRONT_FACE_CLOCKWISE
    w_f32(rast[0..8]~, 56, 1.0f32); // lineWidth = 1.0

    var ms: [u64; 6] = [0u64; 6]; // VkPipelineMultisampleStateCreateInfo = 48B
    w_u32(ms[0..6]~, 0, 24u32);
    w_u32(ms[0..6]~, 20, 1u32);   // VK_SAMPLE_COUNT_1_BIT

    // Premultiplied alpha blending: SRC_ONE, ONE_MINUS_SRC_ALPHA, ADD
    var cba: [u64; 4] = [0u64; 4]; // VkPipelineColorBlendAttachmentState = 32B
    w_u32(cba[0..4]~, 0, 1u32);    // blendEnable = VK_TRUE
    w_u32(cba[0..4]~, 4, 1u32);    // srcColorBlendFactor = VK_BLEND_FACTOR_ONE
    w_u32(cba[0..4]~, 8, 7u32);    // dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
    w_u32(cba[0..4]~, 12, 0u32);   // colorBlendOp = VK_BLEND_OP_ADD
    w_u32(cba[0..4]~, 16, 1u32);   // srcAlphaBlendFactor = VK_BLEND_FACTOR_ONE
    w_u32(cba[0..4]~, 20, 7u32);   // dstAlphaBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA
    w_u32(cba[0..4]~, 24, 0u32);   // alphaBlendOp = VK_BLEND_OP_ADD
    w_u32(cba[0..4]~, 28, 15u32);  // RGBA write mask

    var cb: [u64; 7] = [0u64; 7]; // VkPipelineColorBlendStateCreateInfo = 56B
    w_u32(cb[0..7]~, 0, 26u32);
    w_u32(cb[0..7]~, 28, 1u32);
    w_u64(cb[0..7]~, 32, u64_buf_addr(cba[0..4]^));

    var dyn_vals: [u64; 1] = [0u64; 1]; // [VIEWPORT(0), SCISSOR(1)]
    w_u32(dyn_vals[0..1]~, 0, 0u32);
    w_u32(dyn_vals[0..1]~, 4, 1u32);

    var dyn_st: [u64; 4] = [0u64; 4]; // VkPipelineDynamicStateCreateInfo = 32B
    w_u32(dyn_st[0..4]~, 0, 27u32);
    w_u32(dyn_st[0..4]~, 20, 2u32);
    w_u64(dyn_st[0..4]~, 24, u64_buf_addr(dyn_vals[0..1]^));

    var gpci: [u64; 18] = [0u64; 18]; // VkGraphicsPipelineCreateInfo = 144B
    w_u32(gpci[0..18]~, 0, 28u32);    // VK_STRUCTURE_TYPE_GRAPHICS_PIPELINE_CREATE_INFO
    w_u32(gpci[0..18]~, 20, 2u32);
    w_u64(gpci[0..18]~, 24, u64_buf_addr(stages[0..12]^));
    w_u64(gpci[0..18]~, 32, u64_buf_addr(vi[0..6]^));
    w_u64(gpci[0..18]~, 40, u64_buf_addr(ia[0..4]^));
    w_u64(gpci[0..18]~, 56, u64_buf_addr(vp_st[0..6]^));
    w_u64(gpci[0..18]~, 64, u64_buf_addr(rast[0..8]^));
    w_u64(gpci[0..18]~, 72, u64_buf_addr(ms[0..6]^));
    w_u64(gpci[0..18]~, 88, u64_buf_addr(cb[0..7]^));
    w_u64(gpci[0..18]~, 96, u64_buf_addr(dyn_st[0..4]^));
    w_u64(gpci[0..18]~, 104, layout);
    w_u64(gpci[0..18]~, 112, render_pass);
    w_u32(gpci[0..18]~, 120, 0u32);
    w_i32(gpci[0..18]~, 136, -1);

    var pipe: u64 = 0u64;
    let rc = vk_call_create_graphics_pipeline(dt.p_create_graphics_pipelines, dev, gpci[0..18]^, pipe~);
    vk_call_destroy_obj(dt.p_destroy_shader_module, dev, vs_mod);
    vk_call_destroy_obj(dt.p_destroy_shader_module, dev, fs_mod);
    if rc != 0 {
        vk_call_destroy_obj(dt.p_destroy_pipeline_layout, dev, layout);
        return false;
    }
    out_layout.* = layout;
    out_pipe.* = pipe;
    return true;
}

fn build_glyph_quad_pipeline(
    dt: VkZuiDeviceTable^,
    dev: c_handle,
    render_pass: u64,
    desc_set_layout: u64,
    shader_dir: [u8]^,
    out_layout: u64~,
    out_pipe: u64~
) -> bool {
    let manifest = zui_gfx.manifest_glyph_quad();
    let ok_manifest = zui_gfx.verify_packed_layout_against_manifest(
        zui_gfx.VertexLayoutKind.GlyphInstanceV1, manifest^
    ) match {
        .ok(_) => { true }
        .err(_) => { false }
    };
    if !ok_manifest { return false; }

    let vs_mod = create_shader_module_from_file(dt, dev, join_path(shader_dir, "zui_glyph_quad.vert.spv").as_slice());
    let fs_mod = create_shader_module_from_file(dt, dev, join_path(shader_dir, "zui_glyph_quad.frag.spv").as_slice());
    if vs_mod == 0u64 || fs_mod == 0u64 {
        vk_call_destroy_obj(dt.p_destroy_shader_module, dev, vs_mod);
        vk_call_destroy_obj(dt.p_destroy_shader_module, dev, fs_mod);
        return false;
    }

    var pcr: [u64; 2] = [0u64; 2];
    w_u32(pcr[0..2]~, 0, 17u32);
    w_u32(pcr[0..2]~, 4, 0u32);
    w_u32(pcr[0..2]~, 8, 16u32);

    var dsl_arr: [u64; 1] = [desc_set_layout];
    var plci: [u64; 6] = [0u64; 6];
    w_u32(plci[0..6]~, 0, 30u32);
    w_u32(plci[0..6]~, 20, 1u32); // setLayoutCount = 1
    w_u64(plci[0..6]~, 24, u64_buf_addr(dsl_arr[0..1]^));
    w_u32(plci[0..6]~, 32, 1u32); // pushConstantRangeCount = 1
    w_u64(plci[0..6]~, 40, u64_buf_addr(pcr[0..2]^));

    var layout: u64 = 0u64;
    if vk_call_create_obj(dt.p_create_pipeline_layout, dev, plci[0..6]^, layout~) != 0 {
        vk_call_destroy_obj(dt.p_destroy_shader_module, dev, vs_mod);
        vk_call_destroy_obj(dt.p_destroy_shader_module, dev, fs_mod);
        return false;
    }

    let entry_main = make_cstr("main");
    let entry_addr = u8_buf_addr(entry_main.as_slice());

    var stages: [u64; 12] = [0u64; 12];
    w_u32(stages[0..12]~, 0, 18u32); w_u32(stages[0..12]~, 20, 1u32); w_u64(stages[0..12]~, 24, vs_mod); w_u64(stages[0..12]~, 32, entry_addr);
    w_u32(stages[0..12]~, 48, 18u32); w_u32(stages[0..12]~, 68, 16u32); w_u64(stages[0..12]~, 72, fs_mod); w_u64(stages[0..12]~, 80, entry_addr);

    var vbind: [u64; 2] = [0u64; 2];
    w_u32(vbind[0..2]~, 0, 0u32);
    w_u32(vbind[0..2]~, 4, zui_gfx.gpu_glyph_instance_stride());
    w_u32(vbind[0..2]~, 8, 1u32);

    // 5 vertex attributes matching `manifest_glyph_quad()` & `zui_glyph_quad.vert` EXACTLY (5 * 16B = 80B = 10 u64s)
    var vattrs: [u64; 10] = [0u64; 10];
    // loc 0: dst_rect vec4 @ 0
    w_u32(vattrs[0..10]~, 0, 0u32); w_u32(vattrs[0..10]~, 4, 0u32); w_u32(vattrs[0..10]~, 8, vk_format_r32g32b32a32_sfloat()); w_u32(vattrs[0..10]~, 12, 0u32);
    // loc 1: uv_rect vec4 @ 16
    w_u32(vattrs[0..10]~, 16, 1u32); w_u32(vattrs[0..10]~, 20, 0u32); w_u32(vattrs[0..10]~, 24, vk_format_r32g32b32a32_sfloat()); w_u32(vattrs[0..10]~, 28, 16u32);
    // loc 2: color vec4 @ 32
    w_u32(vattrs[0..10]~, 32, 2u32); w_u32(vattrs[0..10]~, 36, 0u32); w_u32(vattrs[0..10]~, 40, vk_format_r32g32b32a32_sfloat()); w_u32(vattrs[0..10]~, 44, 32u32);
    // loc 3: atlas_page uint @ 48
    w_u32(vattrs[0..10]~, 48, 3u32); w_u32(vattrs[0..10]~, 52, 0u32); w_u32(vattrs[0..10]~, 56, vk_format_r32_uint()); w_u32(vattrs[0..10]~, 60, 48u32);
    // loc 4: flags uint @ 52
    w_u32(vattrs[0..10]~, 64, 4u32); w_u32(vattrs[0..10]~, 68, 0u32); w_u32(vattrs[0..10]~, 72, vk_format_r32_uint()); w_u32(vattrs[0..10]~, 76, 52u32);

    var vi: [u64; 6] = [0u64; 6];
    w_u32(vi[0..6]~, 0, 19u32);
    w_u32(vi[0..6]~, 20, 1u32); w_u64(vi[0..6]~, 24, u64_buf_addr(vbind[0..2]^));
    w_u32(vi[0..6]~, 32, 5u32); w_u64(vi[0..6]~, 40, u64_buf_addr(vattrs[0..10]^));

    var ia: [u64; 4] = [0u64; 4];
    w_u32(ia[0..4]~, 0, 20u32); w_u32(ia[0..4]~, 20, 3u32);

    var vp_st: [u64; 6] = [0u64; 6];
    w_u32(vp_st[0..6]~, 0, 22u32); w_u32(vp_st[0..6]~, 20, 1u32); w_u32(vp_st[0..6]~, 32, 1u32);

    var rast: [u64; 8] = [0u64; 8];
    w_u32(rast[0..8]~, 0, 23u32); w_u32(rast[0..8]~, 36, 1u32); w_f32(rast[0..8]~, 56, 1.0f32);

    var ms: [u64; 6] = [0u64; 6];
    w_u32(ms[0..6]~, 0, 24u32); w_u32(ms[0..6]~, 20, 1u32);

    var cba: [u64; 4] = [0u64; 4];
    w_u32(cba[0..4]~, 0, 1u32); w_u32(cba[0..4]~, 4, 1u32); w_u32(cba[0..4]~, 8, 7u32);
    w_u32(cba[0..4]~, 16, 1u32); w_u32(cba[0..4]~, 20, 7u32); w_u32(cba[0..4]~, 28, 15u32);

    var cb: [u64; 7] = [0u64; 7];
    w_u32(cb[0..7]~, 0, 26u32); w_u32(cb[0..7]~, 28, 1u32); w_u64(cb[0..7]~, 32, u64_buf_addr(cba[0..4]^));

    var dyn_vals: [u64; 1] = [0u64; 1];
    w_u32(dyn_vals[0..1]~, 0, 0u32); w_u32(dyn_vals[0..1]~, 4, 1u32);
    var dyn_st: [u64; 4] = [0u64; 4];
    w_u32(dyn_st[0..4]~, 0, 27u32); w_u32(dyn_st[0..4]~, 20, 2u32); w_u64(dyn_st[0..4]~, 24, u64_buf_addr(dyn_vals[0..1]^));

    var gpci: [u64; 18] = [0u64; 18];
    w_u32(gpci[0..18]~, 0, 28u32);
    w_u32(gpci[0..18]~, 20, 2u32); w_u64(gpci[0..18]~, 24, u64_buf_addr(stages[0..12]^));
    w_u64(gpci[0..18]~, 32, u64_buf_addr(vi[0..6]^));
    w_u64(gpci[0..18]~, 40, u64_buf_addr(ia[0..4]^));
    w_u64(gpci[0..18]~, 56, u64_buf_addr(vp_st[0..6]^));
    w_u64(gpci[0..18]~, 64, u64_buf_addr(rast[0..8]^));
    w_u64(gpci[0..18]~, 72, u64_buf_addr(ms[0..6]^));
    w_u64(gpci[0..18]~, 88, u64_buf_addr(cb[0..7]^));
    w_u64(gpci[0..18]~, 96, u64_buf_addr(dyn_st[0..4]^));
    w_u64(gpci[0..18]~, 104, layout);
    w_u64(gpci[0..18]~, 112, render_pass);
    w_u32(gpci[0..18]~, 120, 0u32);
    w_i32(gpci[0..18]~, 136, -1);

    var pipe: u64 = 0u64;
    let rc = vk_call_create_graphics_pipeline(dt.p_create_graphics_pipelines, dev, gpci[0..18]^, pipe~);
    vk_call_destroy_obj(dt.p_destroy_shader_module, dev, vs_mod);
    vk_call_destroy_obj(dt.p_destroy_shader_module, dev, fs_mod);
    if rc != 0 {
        vk_call_destroy_obj(dt.p_destroy_pipeline_layout, dev, layout);
        return false;
    }
    out_layout.* = layout;
    out_pipe.* = pipe;
    return true;
}

fn mix_renderer_id(seed0: u64, seed1: u64, seed2: u64, seed3: u64, seed4: u64) -> u64 {
    var h = seed0 |^ (seed1 *% 11400714819323198485u64);
    h = (h |^ (h >> 30u64)) *% 13787848793156543929u64;
    h = h |^ seed2;
    h = (h |^ (h >> 27u64)) *% 10723151780598845931u64;
    h = h |^ (seed3 *% 2654435761u64) |^ seed4;
    h = h |^ (h >> 31u64);
    if h == 0u64 {
        h = 1u64;
    }
    return h;
}

impl ZuiVulkanRenderer {
    // Initializes ZUI GPU pipelines, R8 glyph atlas, and triple-buffered upload slots on
    // BORROWED host handles. NEVER creates a VkDevice, window, queue, or render pass!
    pub fn init_borrowed(
        p_get_dev_proc: c_handle,
        borrowed_device: c_handle,
        mem_props: VkMemoryPropsRaw,
        borrowed_render_pass: u64,
        color_format: u32,
        shader_dir: [u8]^
    ) -> ZuiVulkanRenderer {
        return ZuiVulkanRenderer.init_borrowed_with_id(
            p_get_dev_proc,
            borrowed_device,
            mem_props,
            borrowed_render_pass,
            color_format,
            shader_dir,
            0u64
        );
    }

    pub fn init_borrowed_with_id(
        p_get_dev_proc: c_handle,
        borrowed_device: c_handle,
        mem_props: VkMemoryPropsRaw,
        borrowed_render_pass: u64,
        color_format: u32,
        shader_dir: [u8]^,
        explicit_renderer_id: u64
    ) -> ZuiVulkanRenderer {
        let dt = VkZuiDeviceTable.load(p_get_dev_proc, borrowed_device);
        let dev_id_raw = c_handle_to_u64(borrowed_device);
        let dev_id = if dev_id_raw != 0u64 { dev_id_raw } else { 1u64 };
        var r = ZuiVulkanRenderer {
            initialized: false,
            color_format: color_format,
            renderer_id: explicit_renderer_id,
            device_id: dev_id,
            borrowed_device: borrowed_device,
            borrowed_render_pass: borrowed_render_pass,
            dt: dt,
            mem_props: mem_props,
            rect_pipeline_layout: 0u64,
            rect_pipeline: 0u64,
            glyph_desc_set_layout: 0u64,
            glyph_desc_pool: 0u64,
            glyph_desc_set: 0u64,
            glyph_pipeline_layout: 0u64,
            glyph_pipeline: 0u64,
            atlas_cpu: GlyphAtlasCpu.new(256, 256),
            atlas_image: 0u64,
            atlas_mem: 0u64,
            atlas_view: 0u64,
            atlas_sampler: 0u64,
            atlas_staging: VkBufferAlloc.empty(),
            atlas_gpu_committed: false,
            atlas_staging_in_flight: false,
            atlas_staging_owner_lease: GpuFrameLease.empty(),
            slots: Vec.new(),
            next_lease_gen: 1u64,
            max_rect_instances_per_slot: 4096u64,
            max_glyph_instances_per_slot: 4096u64,
            device_idle_failed: false,
            destroy_skipped_in_flight: false,
            destroy_deferred: false,
            destroyed_gpu_resources: false,
            device_lost_teardown: false,
            cold_pipeline_create_us: 0u64,
            pipelines_created_count: 0u64,
            pipeline_cache_hits: 0u64,
            prepass_uploads_count: 0u64,
            in_pass_uploads_count: 0u64,
            degraded_missing_glyphs_total: 0u64,
            zui_devices_created: 0u64,
            zui_queues_submitted: 0u64,
            zui_render_passes_ended: 0u64,
            total_batches_recorded: 0u64,
            total_instances_drawn: 0u64,
            submitted_frames: 0u64,
            completed_frames: 0u64,
            reclaimed_slots: 0u64,
            cancelled_frames: 0u64,
            submit_failed_frames: 0u64,
        };
        if !r.dt.is_valid() || borrowed_device == c_null() || borrowed_render_pass == 0u64 {
            return r;
        }

        let resolved_dir = resolve_shader_dir(shader_dir);
        let dir_sl = resolved_dir.as_slice();

        // 1. Create R8_UNORM 256x256 glyph atlas VkImage + VkImageView + VkSampler + staging buffer
        var ici: [u64; 11] = [0u64; 11]; // VkImageCreateInfo = 88B
        w_u32(ici[0..11]~, 0, 14u32);    // VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
        w_u32(ici[0..11]~, 20, 1u32);    // VK_IMAGE_TYPE_2D
        w_u32(ici[0..11]~, 24, vk_format_r8_unorm());
        w_u32(ici[0..11]~, 28, 256u32);
        w_u32(ici[0..11]~, 32, 256u32);
        w_u32(ici[0..11]~, 36, 1u32);
        w_u32(ici[0..11]~, 40, 1u32);    // mipLevels
        w_u32(ici[0..11]~, 44, 1u32);    // arrayLayers
        w_u32(ici[0..11]~, 48, 1u32);    // VK_SAMPLE_COUNT_1_BIT
        w_u32(ici[0..11]~, 52, 0u32);    // VK_IMAGE_TILING_OPTIMAL
        w_u32(ici[0..11]~, 56, 6u32);    // TRANSFER_DST (2) | SAMPLED (4)
        w_u32(ici[0..11]~, 60, 0u32);    // VK_SHARING_MODE_EXCLUSIVE
        w_u32(ici[0..11]~, 80, 0u32);    // VK_IMAGE_LAYOUT_UNDEFINED
        if vk_call_create_obj(r.dt.p_create_image, borrowed_device, ici[0..11]^, r.atlas_image~) != 0 {
            r.destroy();
            return r;
        }
        var ireqs: [u64; 3] = [0u64; 3];
        vk_call_get_mem_reqs(r.dt.p_get_img_mem_reqs, borrowed_device, r.atlas_image, ireqs[0..3]~);
        let imem_size = r_u64(ireqs[0..3]^, 0);
        let itype_bits = r_u32(ireqs[0..3]^, 16);
        var imem_idx = r.mem_props.find_memory_type(itype_bits, 1u32); // DEVICE_LOCAL
        if imem_idx < 0 { imem_idx = r.mem_props.find_memory_type(itype_bits, 0u32); }
        if imem_idx < 0 {
            r.destroy();
            return r;
        }
        var imai: [u64; 4] = [0u64; 4];
        w_u32(imai[0..4]~, 0, 5u32);
        w_u64(imai[0..4]~, 16, imem_size);
        w_u32(imai[0..4]~, 24, u32(imem_idx));
        if vk_call_create_obj(r.dt.p_alloc_memory, borrowed_device, imai[0..4]^, r.atlas_mem~) != 0 {
            r.destroy();
            return r;
        }
        if vk_call_bind_mem(r.dt.p_bind_img_mem, borrowed_device, r.atlas_image, r.atlas_mem, 0u64) != 0 {
            r.destroy();
            return r;
        }

        var ivci: [u64; 10] = [0u64; 10]; // VkImageViewCreateInfo = 80B
        w_u32(ivci[0..10]~, 0, 15u32);
        w_u64(ivci[0..10]~, 24, r.atlas_image);
        w_u32(ivci[0..10]~, 32, 1u32);    // VK_IMAGE_VIEW_TYPE_2D
        w_u32(ivci[0..10]~, 36, vk_format_r8_unorm());
        // subresourceRange @ 56: aspect=COLOR(1), baseMip=0, levelCount=1, baseLayer=0, layerCount=1
        w_u32(ivci[0..10]~, 56, 1u32);
        w_u32(ivci[0..10]~, 64, 1u32);
        w_u32(ivci[0..10]~, 72, 1u32);
        if vk_call_create_obj(r.dt.p_create_image_view, borrowed_device, ivci[0..10]^, r.atlas_view~) != 0 {
            r.destroy();
            return r;
        }

        var sci: [u64; 10] = [0u64; 10]; // VkSamplerCreateInfo = 80B
        w_u32(sci[0..10]~, 0, 31u32);
        w_u32(sci[0..10]~, 20, 1u32);    // magFilter = LINEAR
        w_u32(sci[0..10]~, 24, 1u32);    // minFilter = LINEAR
        w_u32(sci[0..10]~, 28, 0u32);    // mipmapMode = NEAREST
        w_u32(sci[0..10]~, 32, 2u32);    // CLAMP_TO_EDGE
        w_u32(sci[0..10]~, 36, 2u32);
        w_u32(sci[0..10]~, 40, 2u32);
        w_f32(sci[0..10]~, 68, 1.0f32);  // maxLod = 1.0
        if vk_call_create_obj(r.dt.p_create_sampler, borrowed_device, sci[0..10]^, r.atlas_sampler~) != 0 {
            r.destroy();
            return r;
        }

        r.atlas_staging = create_host_visible_buffer(r.dt^, borrowed_device, r.mem_props^, 65536u64, 1u32); // TRANSFER_SRC
        if r.atlas_staging.buf == 0u64 {
            r.destroy();
            return r;
        }

        // 2. Descriptor set layout (binding 0 = combined_image_sampler in FRAGMENT stage), pool, set
        var dslb: [u64; 3] = [0u64; 3]; // VkDescriptorSetLayoutBinding = 24B
        w_u32(dslb[0..3]~, 0, 0u32);    // binding 0
        w_u32(dslb[0..3]~, 4, 1u32);    // VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
        w_u32(dslb[0..3]~, 8, 1u32);    // descriptorCount = 1
        w_u32(dslb[0..3]~, 12, 16u32);  // VK_SHADER_STAGE_FRAGMENT_BIT

        var dslci: [u64; 4] = [0u64; 4]; // VkDescriptorSetLayoutCreateInfo = 32B
        w_u32(dslci[0..4]~, 0, 32u32);
        w_u32(dslci[0..4]~, 20, 1u32);
        w_u64(dslci[0..4]~, 24, u64_buf_addr(dslb[0..3]^));
        if vk_call_create_obj(r.dt.p_create_desc_set_layout, borrowed_device, dslci[0..4]^, r.glyph_desc_set_layout~) != 0 {
            r.destroy();
            return r;
        }

        var dps: [u64; 1] = [0u64; 1]; // VkDescriptorPoolSize = 8B
        w_u32(dps[0..1]~, 0, 1u32);    // COMBINED_IMAGE_SAMPLER
        w_u32(dps[0..1]~, 4, 1u32);

        var dpci: [u64; 5] = [0u64; 5]; // VkDescriptorPoolCreateInfo = 40B
        w_u32(dpci[0..5]~, 0, 33u32);
        w_u32(dpci[0..5]~, 20, 1u32);   // maxSets = 1
        w_u32(dpci[0..5]~, 24, 1u32);
        w_u64(dpci[0..5]~, 32, u64_buf_addr(dps[0..1]^));
        if vk_call_create_obj(r.dt.p_create_desc_pool, borrowed_device, dpci[0..5]^, r.glyph_desc_pool~) != 0 {
            r.destroy();
            return r;
        }

        var dsl_one: [u64; 1] = [r.glyph_desc_set_layout];
        var dsai: [u64; 5] = [0u64; 5]; // VkDescriptorSetAllocateInfo = 40B
        w_u32(dsai[0..5]~, 0, 34u32);
        w_u64(dsai[0..5]~, 16, r.glyph_desc_pool);
        w_u32(dsai[0..5]~, 24, 1u32);
        w_u64(dsai[0..5]~, 32, u64_buf_addr(dsl_one[0..1]^));
        if vk_call_alloc_desc_sets(r.dt.p_alloc_desc_sets, borrowed_device, dsai[0..5]^, r.glyph_desc_set~) != 0 {
            r.destroy();
            return r;
        }

        // Write descriptor set binding 0 -> (atlas_sampler, atlas_view, SHADER_READ_ONLY_OPTIMAL)
        var dii: [u64; 3] = [0u64; 3]; // VkDescriptorImageInfo = 24B
        w_u64(dii[0..3]~, 0, r.atlas_sampler);
        w_u64(dii[0..3]~, 8, r.atlas_view);
        w_u32(dii[0..3]~, 16, 5u32);   // VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL

        var wds: [u64; 8] = [0u64; 8]; // VkWriteDescriptorSet = 64B
        w_u32(wds[0..8]~, 0, 35u32);
        w_u64(wds[0..8]~, 16, r.glyph_desc_set);
        w_u32(wds[0..8]~, 24, 0u32);   // dstBinding = 0
        w_u32(wds[0..8]~, 32, 1u32);   // descriptorCount = 1
        w_u32(wds[0..8]~, 36, 1u32);   // COMBINED_IMAGE_SAMPLER
        w_u64(wds[0..8]~, 40, u64_buf_addr(dii[0..3]^));
        vk_call_update_desc_sets(r.dt.p_update_desc_sets, borrowed_device, 1u32, wds[0..8]^);

        // 3. Create triple-buffered lease-owned GPU upload slots (each holds 4096 rects + 4096 glyphs)
        let rect_buf_bytes = r.max_rect_instances_per_slot * 64u64;
        let glyph_buf_bytes = r.max_glyph_instances_per_slot * 64u64;
        var si: i64 = 0;
        while si < 3 {
            let rb = create_host_visible_buffer(r.dt^, borrowed_device, r.mem_props^, rect_buf_bytes, 128u32); // VERTEX_BUFFER
            let gb = create_host_visible_buffer(r.dt^, borrowed_device, r.mem_props^, glyph_buf_bytes, 128u32);
            if rb.buf == 0u64 || gb.buf == 0u64 {
                var trb = rb;
                var tgb = gb;
                destroy_buffer_alloc(r.dt^, borrowed_device, trb~);
                destroy_buffer_alloc(r.dt^, borrowed_device, tgb~);
                r.destroy();
                return r;
            }
            r.slots.push(UploadRingSlot {
                state: 0u32,
                renderer_id: 0u64,
                device_id: 0u64,
                ticket_id: 0u64,
                lease_gen: 0u64,
                holds_atlas_staging: false,
                rect_buf: rb,
                glyph_buf: gb,
            });
            si += 1;
        }

        // 4. Cold pipeline creation (measured in microseconds!)
        let t0_ns = monotonic_now_ns();
        let ok_rect = build_rect_sdf_pipeline(
            r.dt^, borrowed_device, borrowed_render_pass, dir_sl,
            r.rect_pipeline_layout~, r.rect_pipeline~
        );
        let ok_glyph = build_glyph_quad_pipeline(
            r.dt^, borrowed_device, borrowed_render_pass, r.glyph_desc_set_layout, dir_sl,
            r.glyph_pipeline_layout~, r.glyph_pipeline~
        );
        let t1_ns = monotonic_now_ns();
        if !ok_rect || !ok_glyph {
            r.destroy();
            return r;
        }
        if r.renderer_id == 0u64 {
            r.renderer_id = mix_renderer_id(
                t1_ns,
                r.atlas_image,
                r.glyph_desc_pool,
                c_handle_to_u64(r.atlas_staging.mapped),
                r.rect_pipeline_layout
            );
        }
        r.cold_pipeline_create_us = if t1_ns >= t0_ns { (t1_ns - t0_ns) / 1000u64 } else { 0u64 };
        r.pipelines_created_count = 2u64;
        r.initialized = true;
        return r;
    }

    pub fn free_slot_count(self^) -> i64 {
        let ss = self.slots.as_slice();
        var n: i64 = 0;
        var i: i64 = 0;
        while i < ss.len() {
            if ss[i].state == 0u32 { n += 1; }
            i += 1;
        }
        return n;
    }

    pub fn reserved_slot_count(self^) -> i64 {
        let ss = self.slots.as_slice();
        var n: i64 = 0;
        var i: i64 = 0;
        while i < ss.len() {
            if ss[i].state == 1u32 { n += 1; }
            i += 1;
        }
        return n;
    }

    pub fn in_flight_slot_count(self^) -> i64 {
        let ss = self.slots.as_slice();
        var n: i64 = 0;
        var i: i64 = 0;
        while i < ss.len() {
            if ss[i].state == 2u32 { n += 1; }
            i += 1;
        }
        return n;
    }

    pub fn occupied_slot_count(self^) -> i64 {
        let ss = self.slots.as_slice();
        var n: i64 = 0;
        var i: i64 = 0;
        while i < ss.len() {
            if ss[i].state != 0u32 { n += 1; }
            i += 1;
        }
        return n;
    }

    pub fn is_atlas_staging_in_flight(self^) -> bool {
        return self.atlas_staging_in_flight;
    }

    pub fn has_active_ticket(self^, ticket_id: u64) -> bool {
        if ticket_id == 0u64 { return false; }
        let ss = self.slots.as_slice();
        var i: i64 = 0;
        while i < ss.len() {
            if ss[i].state != 0u32 && ss[i].ticket_id == ticket_id {
                return true;
            }
            i += 1;
        }
        return false;
    }

    fn find_free_slot(self^) -> i64 {
        let ss = self.slots.as_slice();
        var i: i64 = 0;
        while i < ss.len() {
            if ss[i].state == 0u32 { return i; }
            i += 1;
        }
        return -1;
    }

    // Single authoritative lease validator enforcing renderer-scoped, device-scoped,
    // slot-scoped, ticket-scoped, and generation-scoped ownership!
    fn validate_lease_slot(self^, lease: GpuFrameLease, expected_state: u32) -> bool {
        if !self.initialized || !lease.is_valid() {
            return false;
        }
        if lease.renderer_id != self.renderer_id || lease.device_id != self.device_id {
            return false;
        }
        if lease.slot_index < 0 || lease.slot_index >= self.slots.len() {
            return false;
        }
        let slot = self.slots.as_slice()[lease.slot_index];
        if slot.state != expected_state
            || slot.renderer_id != self.renderer_id
            || slot.device_id != self.device_id
            || slot.ticket_id != lease.ticket_id
            || slot.lease_gen != lease.generation
        {
            return false;
        }
        return true;
    }

    // Core pre-pass preparation consuming single-authority `zui_gfx.PreparedGpuBatches`!
    // ZERO duplicate `DrawList` traversal inside `zui_vulkan_backend`.
    // Validates ALL preconditions BEFORE reserving/occupying any ring slot or mutating atlas state:
    //   1. Renderer initialized & non-zero ticket_id
    //   2. `gpu_batches.valid` and within `max_rect_instances_per_slot` & `max_glyph_instances_per_slot`
    //      (otherwise fail-closed `CapacityExceeded` with 0 slots occupied!)
    //   3. No duplicate active (Reserved or InFlight) slot already holding `ticket_id`
    //      (otherwise `DuplicateActiveTicket` with 0 slots occupied!)
    //   4. Three-state atlas readiness (`CpuOnly` -> `PendingUpload { owner_lease }` -> `GpuCommitted`):
    //      - If `allow_atlas_upload == true` and `prepass_cmd == c_null()` while any requested
    //        glyph/mask is not `GpuCommitted` -> `NeedsUpload` (0 slots occupied, 0 uploads, 0 glyphs!)
    //      - If `allow_atlas_upload == true` and `prepass_cmd != c_null()` and an upload is needed
    //        while the shared atlas staging buffer is already in-flight -> `StagingBusy` (0 slots!)
    //      - If `allow_atlas_upload == false` (borrowed-pass degrade mode) -> NEVER uploads and NEVER
    //        consumes another frame's uncommitted `PendingUpload` glyphs; any glyph not `GpuCommitted`
    //        cleanly emits a visible degraded fallback box!
    //   5. Free triple-buffered upload slot available (otherwise `NoFreeSlot`).
    pub fn prepare_prepared_batches_before_pass(
        self~,
        prepass_cmd: c_handle,
        gpu_batches: zui_gfx.PreparedGpuBatches^,
        masks: [zui_abi.GlyphMask]^,
        ticket_id: u64,
        allow_atlas_upload: bool
    ) -> PreparedGpuFrame {
        if !self.initialized || ticket_id == 0u64 {
            return PreparedGpuFrame.failed(zui_gfx.GpuPrepareStatus.InvalidState);
        }
        if self.destroy_deferred {
            return PreparedGpuFrame.failed(zui_gfx.GpuPrepareStatus.RendererClosing);
        }
        if !gpu_batches.valid {
            return PreparedGpuFrame.failed(gpu_batches.status);
        }

        let rects = gpu_batches.rect_instances.as_slice();
        let greqs = gpu_batches.glyph_requests.as_slice();
        if u64(rects.len()) > self.max_rect_instances_per_slot
            || u64(greqs.len()) > self.max_glyph_instances_per_slot
        {
            return PreparedGpuFrame.failed(zui_gfx.GpuPrepareStatus.CapacityExceeded);
        }

        // Reject duplicate active ticket BEFORE reserving a second upload slot!
        if self.has_active_ticket(ticket_id) {
            return PreparedGpuFrame.failed(zui_gfx.GpuPrepareStatus.DuplicateActiveTicket);
        }

        // Check committed GPU atlas readiness BEFORE occupying any slot or mutating CPU atlas state.
        var has_uncommitted_requested_glyph = false;
        var has_pending_or_cpu_requested_glyph = false;
        var gi_chk: i64 = 0;
        while gi_chk < greqs.len() {
            let committed_idx = if self.atlas_gpu_committed {
                self.atlas_cpu.find_committed_gpu_glyph(
                    greqs[gi_chk].font, greqs[gi_chk].glyph_id, greqs[gi_chk].pixel_size_q4
                )
            } else {
                -1
            };
            if committed_idx < 0 {
                has_uncommitted_requested_glyph = true;
                if self.atlas_cpu.find_glyph(
                    greqs[gi_chk].font, greqs[gi_chk].glyph_id, greqs[gi_chk].pixel_size_q4
                ) >= 0 {
                    has_pending_or_cpu_requested_glyph = true;
                }
            }
            gi_chk += 1;
        }

        var has_uncommitted_mask = false;
        if allow_atlas_upload {
            var mi_chk: i64 = 0;
            while mi_chk < masks.len() {
                let m = masks[mi_chk]^;
                if m.pixel_size_q4 > 0u32 && m.width > 0 && m.height > 0 && m.pixels.len() >= m.width * m.height {
                    if !self.atlas_gpu_committed
                        || self.atlas_cpu.find_committed_gpu_glyph(m.font, m.glyph_id, m.pixel_size_q4) < 0
                    {
                        has_uncommitted_mask = true;
                        break;
                    }
                }
                mi_chk += 1;
            }
        }

        var will_upload_atlas = false;
        if allow_atlas_upload {
            if prepass_cmd == c_null() {
                // Caller requested upload without a pre-pass command buffer while glyphs/atlas are not GpuCommitted!
                if has_uncommitted_requested_glyph
                    || has_uncommitted_mask
                    || self.atlas_cpu.dirty
                    || self.atlas_cpu.has_cpu_only_entries()
                {
                    return PreparedGpuFrame.failed(zui_gfx.GpuPrepareStatus.NeedsUpload);
                }
            } else {
                will_upload_atlas = has_uncommitted_mask
                    || has_pending_or_cpu_requested_glyph
                    || self.atlas_cpu.dirty
                    || self.atlas_cpu.has_cpu_only_entries()
                    || (!self.atlas_gpu_committed && (greqs.len() > 0 || masks.len() > 0));
                if will_upload_atlas && self.atlas_staging_in_flight {
                    // Shared atlas staging buffer is still owned by an uncompleted/unsubmitted frame!
                    return PreparedGpuFrame.failed(zui_gfx.GpuPrepareStatus.StagingBusy);
                }
            }
        }

        let slot_idx = self.find_free_slot();
        if slot_idx < 0 {
            return PreparedGpuFrame.failed(zui_gfx.GpuPrepareStatus.NoFreeSlot);
        }

        let lease_gen = self.next_lease_gen;
        self.next_lease_gen += 1u64;
        let lease = GpuFrameLease {
            renderer_id: self.renderer_id,
            device_id: self.device_id,
            ticket_id: ticket_id,
            generation: lease_gen,
            slot_index: slot_idx,
        };
        var prepass_uploads: u64 = 0u64;
        var holds_staging = false;

        // 1. Pre-pass glyph atlas upload strictly OUTSIDE render pass (only when prepass_cmd != null & staging free)
        if will_upload_atlas {
            var m: i64 = 0;
            while m < masks.len() {
                let _ = self.atlas_cpu.insert_mask(masks[m]^);
                m += 1;
            }
            if self.atlas_cpu.dirty || self.atlas_cpu.has_cpu_only_entries() || !self.atlas_gpu_committed {
                copy_bytes_to_mapped(self.atlas_staging.mapped, 0usize, self.atlas_cpu.pixels.as_slice());

                // Barrier 1: oldLayout (UNDEFINED or SHADER_READ_ONLY) -> TRANSFER_DST_OPTIMAL
                var b1: [u64; 9] = [0u64; 9]; // VkImageMemoryBarrier = 72B
                w_u32(b1[0..9]~, 0, 45u32);   // VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER
                w_u32(b1[0..9]~, 16, if self.atlas_gpu_committed { 32u32 } else { 0u32 }); // srcAccess
                w_u32(b1[0..9]~, 20, 4096u32); // dstAccess = TRANSFER_WRITE
                w_u32(b1[0..9]~, 24, if self.atlas_gpu_committed { 5u32 } else { 0u32 });  // oldLayout
                w_u32(b1[0..9]~, 28, 7u32);    // newLayout = TRANSFER_DST_OPTIMAL
                w_u32(b1[0..9]~, 32, 4294967295u32); // VK_QUEUE_FAMILY_IGNORED
                w_u32(b1[0..9]~, 36, 4294967295u32);
                w_u64(b1[0..9]~, 40, self.atlas_image);
                w_u32(b1[0..9]~, 48, 1u32);    // aspect COLOR
                w_u32(b1[0..9]~, 56, 1u32);    // levelCount = 1
                w_u32(b1[0..9]~, 64, 1u32);    // layerCount = 1
                vk_call_cmd_pipeline_barrier_img(
                    self.dt.p_cmd_pipeline_barrier,
                    prepass_cmd,
                    if self.atlas_gpu_committed { 128u32 } else { 1u32 }, // FRAGMENT_SHADER or TOP_OF_PIPE
                    4096u32, // TRANSFER
                    b1[0..9]^
                );

                var region: [u64; 7] = [0u64; 7]; // VkBufferImageCopy = 56B
                w_u64(region[0..7]~, 0, 0u64);
                w_u32(region[0..7]~, 16, 1u32); // aspect COLOR
                w_u32(region[0..7]~, 28, 1u32); // layerCount = 1
                w_u32(region[0..7]~, 44, u32(self.atlas_cpu.width));
                w_u32(region[0..7]~, 48, u32(self.atlas_cpu.height));
                w_u32(region[0..7]~, 52, 1u32);
                vk_call_cmd_copy_buf_to_img(
                    self.dt.p_cmd_copy_buf_to_img,
                    prepass_cmd,
                    self.atlas_staging.buf,
                    self.atlas_image,
                    7u32, // TRANSFER_DST_OPTIMAL
                    region[0..7]^
                );

                // Barrier 2: TRANSFER_DST_OPTIMAL -> SHADER_READ_ONLY_OPTIMAL
                var b2: [u64; 9] = [0u64; 9];
                w_u32(b2[0..9]~, 0, 45u32);
                w_u32(b2[0..9]~, 16, 4096u32); // TRANSFER_WRITE
                w_u32(b2[0..9]~, 20, 32u32);   // SHADER_READ
                w_u32(b2[0..9]~, 24, 7u32);    // TRANSFER_DST_OPTIMAL
                w_u32(b2[0..9]~, 28, 5u32);    // SHADER_READ_ONLY_OPTIMAL
                w_u32(b2[0..9]~, 32, 4294967295u32);
                w_u32(b2[0..9]~, 36, 4294967295u32);
                w_u64(b2[0..9]~, 40, self.atlas_image);
                w_u32(b2[0..9]~, 48, 1u32);
                w_u32(b2[0..9]~, 56, 1u32);
                w_u32(b2[0..9]~, 64, 1u32);
                vk_call_cmd_pipeline_barrier_img(
                    self.dt.p_cmd_pipeline_barrier,
                    prepass_cmd,
                    4096u32, // TRANSFER
                    128u32,  // FRAGMENT_SHADER
                    b2[0..9]^
                );

                // Newly uploaded glyphs transition CpuOnly -> PendingUpload (owned strictly by `lease`).
                // They are drawable by THIS frame (same cmd buffer) ONLY; other frames MUST NOT see them
                // as ready until `on_host_fence_completed(lease)` promotes them to `GpuCommitted`!
                let _ = self.atlas_cpu.mark_cpu_only_as_pending_upload(lease);
                self.atlas_staging_in_flight = true;
                self.atlas_staging_owner_lease = lease;
                holds_staging = true;
                prepass_uploads += 1u64;
                self.prepass_uploads_count += 1u64;
            }
        }

        // 2. Serialize `PreparedGpuBatches.rect_instances` into 64B packed vertex bytes
        var rect_bytes: Vec<u8> = Vec.new();
        let _ = rect_bytes.reserve(rects.len() * 64);
        var ri: i64 = 0;
        while ri < rects.len() {
            zui_gfx.pack_rect_instance_bytes(rects[ri], rect_bytes~);
            ri += 1;
        }

        // 3. Resolve `PreparedGpuBatches.glyph_requests` strictly against glyphs ready for THIS `lease`
        //    matching exact `(font, glyph_id, pixel_size_q4)` (`GpuCommitted` globally OR `PendingUpload` owned by `lease`).
        var glyph_bytes: Vec<u8> = Vec.new();
        let _ = glyph_bytes.reserve(greqs.len() * 64);
        var gpu_ready_glyphs: u32 = 0u32;
        var degraded: u64 = 0u64;
        var gi: i64 = 0;
        while gi < greqs.len() {
            let req = greqs[gi];
            let atlas_idx = self.atlas_cpu.find_gpu_ready_for_lease(
                req.font, req.glyph_id, req.pixel_size_q4, lease
            );
            if atlas_idx >= 0 {
                let ae = self.atlas_cpu.entries.as_slice()[atlas_idx];
                let gx = req.baseline_x_px + f64(ae.bearing_x);
                let gy = req.baseline_y_px - f64(ae.bearing_y);
                let dst_r = zui_abi.RectF.new(gx, gy, f64(ae.w), f64(ae.h));
                let ginst = zui_gfx.GpuGlyphInstanceV1.new(
                    dst_r, ae.u0, ae.v0, ae.u1, ae.v1, req.color, 0u32, 0u32
                );
                zui_gfx.pack_glyph_instance_bytes(ginst, glyph_bytes~);
                gpu_ready_glyphs += 1u32;
            } else {
                // Not GPU-committed (and not uploaded in this frame's own pre-pass) -> visible fallback box
                let fsz = zui_abi.f64_max(8.0, req.font_size_px);
                let gw = zui_abi.f64_max(6.0, fsz * 0.55);
                let gh = zui_abi.f64_max(8.0, fsz * 0.78);
                let dst_r = zui_abi.RectF.new(
                    req.baseline_x_px,
                    req.baseline_y_px - gh,
                    gw,
                    gh
                );
                let fallback = zui_gfx.GpuGlyphInstanceV1.degraded_fallback(dst_r, req.color);
                zui_gfx.pack_glyph_instance_bytes(fallback, glyph_bytes~);
                degraded += 1u64;
                self.degraded_missing_glyphs_total += 1u64;
            }
            gi += 1;
        }

        // 4. Copy authoritative ordered batch slices from `zui_gfx.PreparedGpuBatches`
        let src_batches = gpu_batches.batches.as_slice();
        var batches: Vec<zui_gfx.GpuBatchSlice> = Vec.new();
        let _ = batches.reserve(src_batches.len());
        var bi: i64 = 0;
        while bi < src_batches.len() {
            batches.push(src_batches[bi]);
            bi += 1;
        }

        // 5. Upload packed instance bytes into the Reserved lease-owned ring slot
        let slot_sl = self.slots.as_mut_slice();
        copy_bytes_to_mapped(slot_sl[slot_idx].rect_buf.mapped, 0usize, rect_bytes.as_slice());
        copy_bytes_to_mapped(slot_sl[slot_idx].glyph_buf.mapped, 0usize, glyph_bytes.as_slice());
        slot_sl[slot_idx].state = 1u32; // Reserved / Prepared
        slot_sl[slot_idx].renderer_id = self.renderer_id;
        slot_sl[slot_idx].device_id = self.device_id;
        slot_sl[slot_idx].ticket_id = ticket_id;
        slot_sl[slot_idx].lease_gen = lease_gen;
        slot_sl[slot_idx].holds_atlas_staging = holds_staging;

        return PreparedGpuFrame {
            valid: true,
            status: zui_gfx.GpuPrepareStatus.Ready,
            lease: lease,
            slot_index: slot_idx,
            ticket_id: ticket_id,
            batches: batches,
            rect_instance_count: u32(rects.len()),
            glyph_instance_count: u32(greqs.len()),
            gpu_ready_glyphs: gpu_ready_glyphs,
            culled_ops: gpu_batches.culled_ops,
            prepass_uploads_this_frame: prepass_uploads,
            degraded_missing_glyphs: degraded,
        };
    }

    // Convenience wrapper that delegates batching/clipping/ordering to `zui_gfx.prepare_gpu_batches_from_draw_list`
    // and then packs into a Vulkan upload slot via `prepare_prepared_batches_before_pass`.
    pub fn prepare_frame_before_pass(
        self~,
        prepass_cmd: c_handle,
        list: zui_2d.DrawList^,
        viewport_w: f64,
        viewport_h: f64,
        scale: f64,
        ticket_id: u64,
        allow_atlas_upload: bool
    ) -> PreparedGpuFrame {
        let gpu_batches = zui_gfx.prepare_gpu_batches_from_draw_list(
            list,
            viewport_w,
            viewport_h,
            scale,
            self.max_rect_instances_per_slot,
            self.max_glyph_instances_per_slot
        );
        return self.prepare_prepared_batches_before_pass(
            prepass_cmd,
            gpu_batches^,
            list.masks.as_slice(),
            ticket_id,
            allow_atlas_upload
        );
    }

    // Called by host INSIDE its already-open `VkRenderPass`!
    // Records ONLY legal in-pass commands (SetViewport, SetScissor, BindPipeline, PushConstants,
    // BindDescriptorSets, BindVertexBuffers, Draw). NEVER creates devices, uploads textures,
    // ends the host render pass, or submits queues!
    pub fn record_into_borrowed_render_pass(
        self~,
        cmd_buf: c_handle,
        viewport_w: u32,
        viewport_h: u32,
        prepared: PreparedGpuFrame^
    ) -> bool {
        if !prepared.valid || cmd_buf == c_null() || self.destroy_deferred {
            return false;
        }
        let lease = prepared.lease;
        if lease.slot_index != prepared.slot_index || !self.validate_lease_slot(lease, 1u32) {
            return false;
        }
        let slot = self.slots.as_slice()[lease.slot_index];

        // Reuse cached pipelines (zero runtime pipeline creation during recording!)
        self.pipeline_cache_hits += 1u64;

        // VkViewport = 24B
        var vp: [u64; 3] = [0u64; 3];
        w_f32(vp[0..3]~, 0, 0.0f32);
        w_f32(vp[0..3]~, 4, 0.0f32);
        w_f32(vp[0..3]~, 8, f32(viewport_w));
        w_f32(vp[0..3]~, 12, f32(viewport_h));
        w_f32(vp[0..3]~, 16, 0.0f32);
        w_f32(vp[0..3]~, 20, 1.0f32);
        vk_call_cmd_set_viewport(self.dt.p_cmd_set_viewport, cmd_buf, vp[0..3]^);

        var pc: [u64; 2] = [0u64; 2]; // 16B: vec2 viewport_px + vec2 _pad
        w_f32(pc[0..2]~, 0, f32(viewport_w));
        w_f32(pc[0..2]~, 4, f32(viewport_h));

        let bs = prepared.batches.as_slice();
        var i: i64 = 0;
        while i < bs.len() {
            let b = bs[i];
            let sx0 = zui_abi.i64_clamp(b.clip_px.x, 0, i64(viewport_w));
            let sy0 = zui_abi.i64_clamp(b.clip_px.y, 0, i64(viewport_h));
            let sx1 = zui_abi.i64_clamp(b.clip_px.x + b.clip_px.w, 0, i64(viewport_w));
            let sy1 = zui_abi.i64_clamp(b.clip_px.y + b.clip_px.h, 0, i64(viewport_h));
            if sx1 > sx0 && sy1 > sy0 && b.instance_count > 0u32 {
                var sc: [u64; 2] = [0u64; 2]; // VkRect2D = 16B
                w_i32(sc[0..2]~, 0, i32(sx0));
                w_i32(sc[0..2]~, 4, i32(sy0));
                w_u32(sc[0..2]~, 8, u32(sx1 - sx0));
                w_u32(sc[0..2]~, 12, u32(sy1 - sy0));
                vk_call_cmd_set_scissor(self.dt.p_cmd_set_scissor, cmd_buf, sc[0..2]^);

                b.shader match {
                    zui_gfx.GpuBatchShaderKind.RectSdf => {
                        vk_call_cmd_bind_pipeline(self.dt.p_cmd_bind_pipeline, cmd_buf, 0u32, self.rect_pipeline);
                        vk_call_cmd_push_constants(self.dt.p_cmd_push_constants, cmd_buf, self.rect_pipeline_layout, 17u32, 0u32, 16u32, pc[0..2]^);
                        vk_call_cmd_bind_vertex_buf(self.dt.p_cmd_bind_vertex_bufs, cmd_buf, slot.rect_buf.buf, 0u64);
                        vk_call_cmd_draw(self.dt.p_cmd_draw, cmd_buf, 6u32, b.instance_count, 0u32, b.first_instance);
                    }
                    zui_gfx.GpuBatchShaderKind.GlyphQuad => {
                        vk_call_cmd_bind_pipeline(self.dt.p_cmd_bind_pipeline, cmd_buf, 0u32, self.glyph_pipeline);
                        vk_call_cmd_push_constants(self.dt.p_cmd_push_constants, cmd_buf, self.glyph_pipeline_layout, 17u32, 0u32, 16u32, pc[0..2]^);
                        vk_call_cmd_bind_desc_set(self.dt.p_cmd_bind_desc_sets, cmd_buf, self.glyph_pipeline_layout, self.glyph_desc_set);
                        vk_call_cmd_bind_vertex_buf(self.dt.p_cmd_bind_vertex_bufs, cmd_buf, slot.glyph_buf.buf, 0u64);
                        vk_call_cmd_draw(self.dt.p_cmd_draw, cmd_buf, 6u32, b.instance_count, 0u32, b.first_instance);
                    }
                };
                self.total_batches_recorded += 1u64;
                self.total_instances_drawn += u64(b.instance_count);
            }
            i += 1;
        }
        return true;
    }

    fn release_reserved_slot_with_lease(self~, lease: GpuFrameLease) -> bool {
        if !self.validate_lease_slot(lease, 1u32) {
            return false;
        }
        let idx = lease.slot_index;
        let holds_staging = self.slots.as_slice()[idx].holds_atlas_staging;
        if holds_staging {
            let _ = self.atlas_cpu.revert_pending_upload_for_lease(lease);
            self.atlas_staging_in_flight = false;
            self.atlas_staging_owner_lease = GpuFrameLease.empty();
        }
        let ss = self.slots.as_mut_slice();
        ss[idx].state = 0u32;
        ss[idx].renderer_id = 0u64;
        ss[idx].device_id = 0u64;
        ss[idx].ticket_id = 0u64;
        ss[idx].lease_gen = 0u64;
        ss[idx].holds_atlas_staging = false;
        self.reclaimed_slots += 1u64;
        return true;
    }

    // Lifecycle abort 1: Host cancels a prepared frame BEFORE `vkQueueSubmit`!
    // Validates exact renderer-scoped `GpuFrameLease`, immediately reclaims the Reserved upload slot,
    // and reverts ONLY `PendingUpload` glyphs owned by `lease` back to `CpuOnly` while releasing staging.
    pub fn cancel_prepared_frame(self~, lease: GpuFrameLease) -> bool {
        if !self.release_reserved_slot_with_lease(lease) {
            return false;
        }
        self.cancelled_frames += 1u64;
        return true;
    }

    // Lifecycle abort 2: Host notifies ZUI that `vkQueueSubmit` failed!
    // Validates exact renderer-scoped `GpuFrameLease`, immediately reclaims the Reserved upload slot,
    // and reverts ONLY `PendingUpload` glyphs owned by `lease` back to `CpuOnly` while releasing staging.
    pub fn on_submit_failed(self~, lease: GpuFrameLease) -> bool {
        if !self.release_reserved_slot_with_lease(lease) {
            return false;
        }
        self.submit_failed_frames += 1u64;
        return true;
    }

    // Lifecycle step 1 (lease-only): Call ONLY AFTER `vkQueueSubmit` succeeds!
    // Validates exact `(renderer_id, device_id, ticket_id, generation, slot_index)` and transitions
    // slot from Reserved/Prepared (1) -> InFlight (2). Rejects new submissions once closing!
    pub fn mark_frame_submitted(self~, lease: GpuFrameLease) -> bool {
        if self.destroy_deferred || !self.validate_lease_slot(lease, 1u32) {
            return false;
        }
        let idx = lease.slot_index;
        let ss = self.slots.as_mut_slice();
        ss[idx].state = 2u32; // InFlight
        self.submitted_frames += 1u64;
        return true;
    }

    // Lifecycle step 2 (lease-only): Host notifies ZUI AFTER `vkWaitForFences` completes!
    // Validates exact `(renderer_id, device_id, ticket_id, generation, slot_index)`, promotes ONLY
    // `PendingUpload` glyphs owned by `lease` -> `GpuCommitted`, releases staging lock if held,
    // and safely reclaims the upload slot.
    // Remains active while `destroy_deferred == true`, and automatically finalizes deferred GPU
    // resource destruction as soon as the last in-flight frame completes!
    pub fn on_host_fence_completed(self~, lease: GpuFrameLease) -> bool {
        if !self.validate_lease_slot(lease, 2u32) {
            return false;
        }
        let idx = lease.slot_index;
        let holds_staging = self.slots.as_slice()[idx].holds_atlas_staging;
        if holds_staging {
            let _ = self.atlas_cpu.commit_pending_upload_for_lease(lease);
            self.atlas_gpu_committed = true;
            self.atlas_staging_in_flight = false;
            self.atlas_staging_owner_lease = GpuFrameLease.empty();
        }
        let ss = self.slots.as_mut_slice();
        ss[idx].state = 0u32; // Free & reclaimed
        ss[idx].renderer_id = 0u64;
        ss[idx].device_id = 0u64;
        ss[idx].ticket_id = 0u64;
        ss[idx].lease_gen = 0u64;
        ss[idx].holds_atlas_staging = false;
        self.completed_frames += 1u64;
        self.reclaimed_slots += 1u64;
        if self.destroy_deferred && self.in_flight_slot_count() == 0 {
            self.destroy_gpu_handles_now();
        }
        return true;
    }

    // Called by host if both `vkWaitForFences` and `vkDeviceWaitIdle` fail so teardown paths
    // record that device idle was not confirmed.
    pub fn mark_device_wait_failed(self~) {
        self.device_idle_failed = true;
    }

    fn destroy_gpu_handles_now(self~) {
        if self.borrowed_device == c_null() || self.destroyed_gpu_resources {
            self.initialized = false;
            self.destroy_deferred = false;
            return;
        }
        let dev = self.borrowed_device;
        var i: i64 = 0;
        while i < self.slots.len() {
            let ss = self.slots.as_mut_slice();
            destroy_buffer_alloc(self.dt^, dev, ss[i].rect_buf~);
            destroy_buffer_alloc(self.dt^, dev, ss[i].glyph_buf~);
            i += 1;
        }
        self.slots.clear();
        destroy_buffer_alloc(self.dt^, dev, self.atlas_staging~);

        vk_call_destroy_obj(self.dt.p_destroy_pipeline, dev, self.rect_pipeline);
        self.rect_pipeline = 0u64;
        vk_call_destroy_obj(self.dt.p_destroy_pipeline_layout, dev, self.rect_pipeline_layout);
        self.rect_pipeline_layout = 0u64;
        vk_call_destroy_obj(self.dt.p_destroy_pipeline, dev, self.glyph_pipeline);
        self.glyph_pipeline = 0u64;
        vk_call_destroy_obj(self.dt.p_destroy_pipeline_layout, dev, self.glyph_pipeline_layout);
        self.glyph_pipeline_layout = 0u64;
        vk_call_destroy_obj(self.dt.p_destroy_desc_pool, dev, self.glyph_desc_pool);
        self.glyph_desc_pool = 0u64;
        vk_call_destroy_obj(self.dt.p_destroy_desc_set_layout, dev, self.glyph_desc_set_layout);
        self.glyph_desc_set_layout = 0u64;
        vk_call_destroy_obj(self.dt.p_destroy_sampler, dev, self.atlas_sampler);
        self.atlas_sampler = 0u64;
        vk_call_destroy_obj(self.dt.p_destroy_image_view, dev, self.atlas_view);
        self.atlas_view = 0u64;
        vk_call_destroy_obj(self.dt.p_destroy_image, dev, self.atlas_image);
        self.atlas_image = 0u64;
        vk_call_destroy_obj(self.dt.p_free_memory, dev, self.atlas_mem);
        self.atlas_mem = 0u64;
        self.atlas_gpu_committed = false;
        self.atlas_staging_in_flight = false;
        self.atlas_staging_owner_lease = GpuFrameLease.empty();
        self.destroy_deferred = false;
        self.destroyed_gpu_resources = true;
        self.initialized = false;
    }

    // Safe normal close: frees ONLY ZUI-owned resources and NEVER destroys borrowed host VkDevice
    // or VkRenderPass. If ANY frame is still InFlight (regardless of `device_idle_failed`), refuses
    // to free GPU handles or clear in-flight slots: marks `destroy_deferred = true` (rejecting new
    // prepares with `RendererClosing`), returns `BusyInFlightDeferred`, and keeps accepting
    // `on_host_fence_completed(lease)` until all in-flight frames finish and auto-finalize teardown!
    pub fn try_destroy(self~) -> RendererDestroyStatus {
        if self.borrowed_device == c_null() || self.destroyed_gpu_resources {
            return RendererDestroyStatus.AlreadyDestroyed;
        }
        if self.in_flight_slot_count() > 0 {
            self.destroy_deferred = true;
            self.destroy_skipped_in_flight = true;
            return RendererDestroyStatus.BusyInFlightDeferred;
        }
        self.destroy_gpu_handles_now();
        return RendererDestroyStatus.Destroyed;
    }

    pub fn destroy(self~) {
        let _ = self.try_destroy();
    }

    // Explicit teardown path after host confirms `vkDeviceWaitIdle == VK_SUCCESS`.
    // If `host_confirmed_idle == false` while frames remain in-flight, refuses teardown and defers!
    pub fn destroy_after_device_idle(self~, host_confirmed_idle: bool) -> RendererDestroyStatus {
        if self.borrowed_device == c_null() || self.destroyed_gpu_resources {
            return RendererDestroyStatus.AlreadyDestroyed;
        }
        if !host_confirmed_idle {
            if self.in_flight_slot_count() > 0 {
                self.destroy_deferred = true;
                self.destroy_skipped_in_flight = true;
                return RendererDestroyStatus.BusyInFlightDeferred;
            }
            self.destroy_gpu_handles_now();
            return RendererDestroyStatus.Destroyed;
        }
        self.destroy_gpu_handles_now();
        return RendererDestroyStatus.DestroyedAfterDeviceIdle;
    }

    // Explicit teardown path after host confirms `VK_ERROR_DEVICE_LOST`.
    pub fn destroy_on_device_lost(self~) -> RendererDestroyStatus {
        if self.borrowed_device == c_null() || self.destroyed_gpu_resources {
            return RendererDestroyStatus.AlreadyDestroyed;
        }
        self.device_lost_teardown = true;
        self.destroy_gpu_handles_now();
        return RendererDestroyStatus.DestroyedOnDeviceLost;
    }
}

// ============================================================================
// Part 6: `VulkanHostHarness` — Simulated External 3D Host (Device/Queue/Pass Owner)
// ============================================================================

pub struct VulkanAdapterInfo {
    pub device_name: Vec<u8>,
    pub device_type: u32,
    pub is_hardware_gpu: bool,
    pub api_version: u32,
    pub driver_version: u32,
    pub vendor_id: u32,
    pub device_id: u32,
}

impl VulkanAdapterInfo {
    pub fn empty() -> VulkanAdapterInfo {
        return VulkanAdapterInfo {
            device_name: Vec.new(),
            device_type: 0u32,
            is_hardware_gpu: false,
            api_version: 0u32,
            driver_version: 0u32,
            vendor_id: 0u32,
            device_id: 0u32,
        };
    }

    pub fn execution_tier_label(self^) -> [u8]^ {
        if self.device_type == vk_phys_dev_type_discrete_gpu() {
            return "Hardware GPU (VK_PHYSICAL_DEVICE_TYPE_DISCRETE_GPU)";
        }
        if self.device_type == vk_phys_dev_type_integrated_gpu() {
            return "Hardware GPU (VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU)";
        }
        if self.device_type == vk_phys_dev_type_virtual_gpu() {
            return "Virtual GPU (VK_PHYSICAL_DEVICE_TYPE_VIRTUAL_GPU)";
        }
        if self.device_type == vk_phys_dev_type_cpu() {
            return "Software Vulkan CPU Device (VK_PHYSICAL_DEVICE_TYPE_CPU)";
        }
        return "Other Vulkan Device (VK_PHYSICAL_DEVICE_TYPE_OTHER)";
    }
}

pub struct GpuRenderResult {
    pub ok: bool,
    pub error_stage: i32,
    pub width: u32,
    pub height: u32,
    pub target_format: u32,
    pub adapter: VulkanAdapterInfo,
    pub rgba_pixels: Vec<u8>,
    pub cold_pipeline_create_us: u64,
    pub cold_frame_total_us: u64,
    pub steady_frame_total_us: u64,
    pub pipelines_created: u64,
    pub pipeline_cache_hits: u64,
    pub batches_recorded: u64,
    pub instances_drawn: u64,
    pub prepass_uploads: u64,
    pub in_pass_uploads: u64,
    pub degraded_missing_glyphs: u64,
    pub zui_devices_created: u64,
    pub zui_queues_submitted: u64,
    pub zui_render_passes_ended: u64,
    pub host_queue_submits: u64,
    pub submitted_frames: u64,
    pub completed_frames: u64,
    pub reclaimed_slots: u64,
    pub gfx_completed_tickets: u64,
    pub gfx_active_slots: i64,
    pub freetype_active: bool,
}

impl GpuRenderResult {
    pub fn failed(stage: i32) -> GpuRenderResult {
        return GpuRenderResult {
            ok: false,
            error_stage: stage,
            width: 0u32,
            height: 0u32,
            target_format: vk_format_r8g8b8a8_unorm(),
            adapter: VulkanAdapterInfo.empty(),
            rgba_pixels: Vec.new(),
            cold_pipeline_create_us: 0u64,
            cold_frame_total_us: 0u64,
            steady_frame_total_us: 0u64,
            pipelines_created: 0u64,
            pipeline_cache_hits: 0u64,
            batches_recorded: 0u64,
            instances_drawn: 0u64,
            prepass_uploads: 0u64,
            in_pass_uploads: 0u64,
            degraded_missing_glyphs: 0u64,
            zui_devices_created: 0u64,
            zui_queues_submitted: 0u64,
            zui_render_passes_ended: 0u64,
            host_queue_submits: 0u64,
            submitted_frames: 0u64,
            completed_frames: 0u64,
            reclaimed_slots: 0u64,
            gfx_completed_tickets: 0u64,
            gfx_active_slots: 0,
            freetype_active: false,
        };
    }
}

pub struct VulkanHostHarness {
    pub ready: bool,
    pub width: u32,
    pub height: u32,
    pub color_format: u32,
    pub adapter: VulkanAdapterInfo,
    pub host_queue_submits: u64,
    pub device_idle_failed: bool,
    pub destroy_skipped_in_flight: bool,
    next_renderer_id: u64,

    vk_lib: c_handle,
    p_get_inst_proc: c_handle,
    p_get_dev_proc: c_handle,
    instance: c_handle,
    phys_dev: c_handle,
    device: c_handle,
    queue: c_handle,
    queue_family: u32,
    mem_props: VkMemoryPropsRaw,
    dt: VkZuiDeviceTable,

    // Host-only Vulkan dispatch pointers
    p_destroy_instance: c_handle,
    p_destroy_device: c_handle,
    p_device_wait_idle: c_handle,
    p_create_cmd_pool: c_handle,
    p_destroy_cmd_pool: c_handle,
    p_alloc_cmd_bufs: c_handle,
    p_reset_cmd_buf: c_handle,
    p_begin_cmd_buf: c_handle,
    p_end_cmd_buf: c_handle,
    p_queue_submit: c_handle,
    p_create_fence: c_handle,
    p_destroy_fence: c_handle,
    p_wait_for_fences: c_handle,
    p_reset_fences: c_handle,
    p_create_render_pass: c_handle,
    p_destroy_render_pass: c_handle,
    p_create_framebuffer: c_handle,
    p_destroy_framebuffer: c_handle,
    p_cmd_begin_render_pass: c_handle,
    p_cmd_end_render_pass: c_handle,
    p_cmd_copy_img_to_buf: c_handle,

    // Host-owned offscreen color target + command buffer + fence + readback buffer
    cmd_pool: u64,
    cmd_buf: c_handle,
    fence: u64,
    color_image: u64,
    color_mem: u64,
    color_view: u64,
    render_pass: u64,
    framebuffer: u64,
    readback_buf: VkBufferAlloc,

    // Host-owned 3D scene pipeline & vertex buffer
    host_3d_layout: u64,
    host_3d_pipeline: u64,
    host_3d_vbuf: VkBufferAlloc,
}

fn build_host_3d_pipeline(
    dt: VkZuiDeviceTable^,
    dev: c_handle,
    render_pass: u64,
    shader_dir: [u8]^,
    out_layout: u64~,
    out_pipe: u64~
) -> bool {
    let vs_mod = create_shader_module_from_file(dt, dev, join_path(shader_dir, "host_3d_scene.vert.spv").as_slice());
    let fs_mod = create_shader_module_from_file(dt, dev, join_path(shader_dir, "host_3d_scene.frag.spv").as_slice());
    if vs_mod == 0u64 || fs_mod == 0u64 {
        vk_call_destroy_obj(dt.p_destroy_shader_module, dev, vs_mod);
        vk_call_destroy_obj(dt.p_destroy_shader_module, dev, fs_mod);
        return false;
    }

    // Push constant: mat4 mvp = 64 bytes in VERTEX stage (1)
    var pcr: [u64; 2] = [0u64; 2];
    w_u32(pcr[0..2]~, 0, 1u32);
    w_u32(pcr[0..2]~, 4, 0u32);
    w_u32(pcr[0..2]~, 8, 64u32);

    var plci: [u64; 6] = [0u64; 6];
    w_u32(plci[0..6]~, 0, 30u32);
    w_u32(plci[0..6]~, 32, 1u32);
    w_u64(plci[0..6]~, 40, u64_buf_addr(pcr[0..2]^));

    var layout: u64 = 0u64;
    if vk_call_create_obj(dt.p_create_pipeline_layout, dev, plci[0..6]^, layout~) != 0 {
        vk_call_destroy_obj(dt.p_destroy_shader_module, dev, vs_mod);
        vk_call_destroy_obj(dt.p_destroy_shader_module, dev, fs_mod);
        return false;
    }

    let entry_main = make_cstr("main");
    let entry_addr = u8_buf_addr(entry_main.as_slice());
    var stages: [u64; 12] = [0u64; 12];
    w_u32(stages[0..12]~, 0, 18u32); w_u32(stages[0..12]~, 20, 1u32); w_u64(stages[0..12]~, 24, vs_mod); w_u64(stages[0..12]~, 32, entry_addr);
    w_u32(stages[0..12]~, 48, 18u32); w_u32(stages[0..12]~, 68, 16u32); w_u64(stages[0..12]~, 72, fs_mod); w_u64(stages[0..12]~, 80, entry_addr);

    // Per-vertex binding 0: stride = 32B (vec3 pos @ 0 + pad4 + vec4 color @ 16), VK_VERTEX_INPUT_RATE_VERTEX (0)
    var vbind: [u64; 2] = [0u64; 2];
    w_u32(vbind[0..2]~, 0, 0u32);
    w_u32(vbind[0..2]~, 4, 32u32);
    w_u32(vbind[0..2]~, 8, 0u32);

    var vattrs: [u64; 4] = [0u64; 4];
    w_u32(vattrs[0..4]~, 0, 0u32); w_u32(vattrs[0..4]~, 4, 0u32); w_u32(vattrs[0..4]~, 8, vk_format_r32g32b32_sfloat()); w_u32(vattrs[0..4]~, 12, 0u32);
    w_u32(vattrs[0..4]~, 16, 1u32); w_u32(vattrs[0..4]~, 20, 0u32); w_u32(vattrs[0..4]~, 24, vk_format_r32g32b32a32_sfloat()); w_u32(vattrs[0..4]~, 28, 16u32);

    var vi: [u64; 6] = [0u64; 6];
    w_u32(vi[0..6]~, 0, 19u32);
    w_u32(vi[0..6]~, 20, 1u32); w_u64(vi[0..6]~, 24, u64_buf_addr(vbind[0..2]^));
    w_u32(vi[0..6]~, 32, 2u32); w_u64(vi[0..6]~, 40, u64_buf_addr(vattrs[0..4]^));

    var ia: [u64; 4] = [0u64; 4];
    w_u32(ia[0..4]~, 0, 20u32); w_u32(ia[0..4]~, 20, 3u32);

    var vp_st: [u64; 6] = [0u64; 6];
    w_u32(vp_st[0..6]~, 0, 22u32); w_u32(vp_st[0..6]~, 20, 1u32); w_u32(vp_st[0..6]~, 32, 1u32);

    var rast: [u64; 8] = [0u64; 8];
    w_u32(rast[0..8]~, 0, 23u32); w_u32(rast[0..8]~, 36, 1u32); w_f32(rast[0..8]~, 56, 1.0f32);

    var ms: [u64; 6] = [0u64; 6];
    w_u32(ms[0..6]~, 0, 24u32); w_u32(ms[0..6]~, 20, 1u32);

    var cba: [u64; 4] = [0u64; 4];
    w_u32(cba[0..4]~, 0, 0u32);  // opaque 3D geometry
    w_u32(cba[0..4]~, 28, 15u32);

    var cb: [u64; 7] = [0u64; 7];
    w_u32(cb[0..7]~, 0, 26u32); w_u32(cb[0..7]~, 28, 1u32); w_u64(cb[0..7]~, 32, u64_buf_addr(cba[0..4]^));

    var dyn_vals: [u64; 1] = [0u64; 1];
    w_u32(dyn_vals[0..1]~, 0, 0u32); w_u32(dyn_vals[0..1]~, 4, 1u32);
    var dyn_st: [u64; 4] = [0u64; 4];
    w_u32(dyn_st[0..4]~, 0, 27u32); w_u32(dyn_st[0..4]~, 20, 2u32); w_u64(dyn_st[0..4]~, 24, u64_buf_addr(dyn_vals[0..1]^));

    var gpci: [u64; 18] = [0u64; 18];
    w_u32(gpci[0..18]~, 0, 28u32);
    w_u32(gpci[0..18]~, 20, 2u32); w_u64(gpci[0..18]~, 24, u64_buf_addr(stages[0..12]^));
    w_u64(gpci[0..18]~, 32, u64_buf_addr(vi[0..6]^));
    w_u64(gpci[0..18]~, 40, u64_buf_addr(ia[0..4]^));
    w_u64(gpci[0..18]~, 56, u64_buf_addr(vp_st[0..6]^));
    w_u64(gpci[0..18]~, 64, u64_buf_addr(rast[0..8]^));
    w_u64(gpci[0..18]~, 72, u64_buf_addr(ms[0..6]^));
    w_u64(gpci[0..18]~, 88, u64_buf_addr(cb[0..7]^));
    w_u64(gpci[0..18]~, 96, u64_buf_addr(dyn_st[0..4]^));
    w_u64(gpci[0..18]~, 104, layout);
    w_u64(gpci[0..18]~, 112, render_pass);
    w_u32(gpci[0..18]~, 120, 0u32);
    w_i32(gpci[0..18]~, 136, -1);

    var pipe: u64 = 0u64;
    let rc = vk_call_create_graphics_pipeline(dt.p_create_graphics_pipelines, dev, gpci[0..18]^, pipe~);
    vk_call_destroy_obj(dt.p_destroy_shader_module, dev, vs_mod);
    vk_call_destroy_obj(dt.p_destroy_shader_module, dev, fs_mod);
    if rc != 0 {
        vk_call_destroy_obj(dt.p_destroy_pipeline_layout, dev, layout);
        return false;
    }
    out_layout.* = layout;
    out_pipe.* = pipe;
    return true;
}

fn push_3d_vertex(out: Vec<u8>~, x: f32, y: f32, z: f32, r: f32, g: f32, b: f32, a: f32) {
    push_f32_le_vec(out, x);
    push_f32_le_vec(out, y);
    push_f32_le_vec(out, z);
    push_f32_le_vec(out, 0.0f32); // pad to 16B
    push_f32_le_vec(out, r);
    push_f32_le_vec(out, g);
    push_f32_le_vec(out, b);
    push_f32_le_vec(out, a);
}

impl VulkanHostHarness {
    pub fn create(width: u32, height: u32, shader_dir: [u8]^) -> VulkanHostHarness {
        let ns_seed = monotonic_now_ns();
        let base_rid = (ns_seed & 281474976710655u64) << 16u64;
        let start_rid = if base_rid != 0u64 { base_rid +% 1u64 } else { 65537u64 };
        var h = VulkanHostHarness {
            ready: false,
            width: width,
            height: height,
            color_format: vk_format_r8g8b8a8_unorm(),
            adapter: VulkanAdapterInfo.empty(),
            host_queue_submits: 0u64,
            device_idle_failed: false,
            destroy_skipped_in_flight: false,
            next_renderer_id: start_rid,
            vk_lib: c_null(),
            p_get_inst_proc: c_null(),
            p_get_dev_proc: c_null(),
            instance: c_null(),
            phys_dev: c_null(),
            device: c_null(),
            queue: c_null(),
            queue_family: 0u32,
            mem_props: VkMemoryPropsRaw.zero(),
            dt: VkZuiDeviceTable.load(c_null(), c_null()),
            p_destroy_instance: c_null(),
            p_destroy_device: c_null(),
            p_device_wait_idle: c_null(),
            p_create_cmd_pool: c_null(),
            p_destroy_cmd_pool: c_null(),
            p_alloc_cmd_bufs: c_null(),
            p_reset_cmd_buf: c_null(),
            p_begin_cmd_buf: c_null(),
            p_end_cmd_buf: c_null(),
            p_queue_submit: c_null(),
            p_create_fence: c_null(),
            p_destroy_fence: c_null(),
            p_wait_for_fences: c_null(),
            p_reset_fences: c_null(),
            p_create_render_pass: c_null(),
            p_destroy_render_pass: c_null(),
            p_create_framebuffer: c_null(),
            p_destroy_framebuffer: c_null(),
            p_cmd_begin_render_pass: c_null(),
            p_cmd_end_render_pass: c_null(),
            p_cmd_copy_img_to_buf: c_null(),
            cmd_pool: 0u64,
            cmd_buf: c_null(),
            fence: 0u64,
            color_image: 0u64,
            color_mem: 0u64,
            color_view: 0u64,
            render_pass: 0u64,
            framebuffer: 0u64,
            readback_buf: VkBufferAlloc.empty(),
            host_3d_layout: 0u64,
            host_3d_pipeline: 0u64,
            host_3d_vbuf: VkBufferAlloc.empty(),
        };

        h.vk_lib = vk_dlopen("libvulkan.so.1");
        if h.vk_lib == c_null() { return h; }
        h.p_get_inst_proc = vk_dlsym(h.vk_lib, "vkGetInstanceProcAddr");
        if h.p_get_inst_proc == c_null() { h.destroy(); return h; }

        let p_create_instance = call_get_instance_proc_addr(h.p_get_inst_proc, c_null(), "vkCreateInstance");
        if p_create_instance == c_null() { h.destroy(); return h; }

        let app_name = make_cstr("zui_vulkan_host");
        let eng_name = make_cstr("zui_w2");
        var app_info: [u64; 6] = [0u64; 6]; // VkApplicationInfo = 48B
        w_u32(app_info[0..6]~, 0, 0u32);    // VK_STRUCTURE_TYPE_APPLICATION_INFO
        w_u64(app_info[0..6]~, 16, u8_buf_addr(app_name.as_slice()));
        w_u32(app_info[0..6]~, 24, 1u32);
        w_u64(app_info[0..6]~, 32, u8_buf_addr(eng_name.as_slice()));
        w_u32(app_info[0..6]~, 40, 1u32);
        w_u32(app_info[0..6]~, 44, vk_make_api_version(1u32, 3u32, 0u32));

        var ici: [u64; 8] = [0u64; 8]; // VkInstanceCreateInfo = 64B
        w_u32(ici[0..8]~, 0, 1u32);    // VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO
        w_u64(ici[0..8]~, 24, u64_buf_addr(app_info[0..6]^));

        var inst_rc: i32 = -1;
        var p_ci = p_create_instance;
        trust {
            let f = (p_ci.^&.cast.<fn(u64^&, c_handle, c_handle~&) -> i32>()).*;
            inst_rc = f(ici[0..8][0].^&, c_null(), h.instance.~&);
        }
        if inst_rc != 0 || h.instance == c_null() { h.destroy(); return h; }

        h.p_destroy_instance = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkDestroyInstance");
        h.p_get_dev_proc = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkGetDeviceProcAddr");
        let p_enum_pd = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkEnumeratePhysicalDevices");
        let p_pd_props = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkGetPhysicalDeviceProperties");
        let p_pd_qfp = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkGetPhysicalDeviceQueueFamilyProperties");
        let p_pd_mem = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkGetPhysicalDeviceMemoryProperties");
        let p_create_dev = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkCreateDevice");
        if p_enum_pd == c_null() || p_pd_props == c_null() || p_pd_qfp == c_null() || p_pd_mem == c_null() || p_create_dev == c_null() {
            h.destroy();
            return h;
        }

        // Enumerate physical devices (up to 16)
        var pd_count: u32 = 0u32;
        var p_ep = p_enum_pd;
        trust {
            let f = (p_ep.^&.cast.<fn(c_handle, u32~&, c_handle) -> i32>()).*;
            let _ = f(h.instance, pd_count.~&, c_null());
        }
        if pd_count == 0u32 { h.destroy(); return h; }
        if pd_count > 16u32 { pd_count = 16u32; }
        var pds: [c_handle; 16] = [c_null(); 16];
        trust {
            let f = (p_ep.^&.cast.<fn(c_handle, u32~&, c_handle~&) -> i32>()).*;
            let _ = f(h.instance, pd_count.~&, pds[0].~&);
        }

        // Pick best physical device (prefer discrete > integrated > virtual > CPU/llvmpipe)
        var best_idx: i64 = 0;
        var best_score: i32 = -1;
        var best_props: [u64; 103] = [0u64; 103]; // VkPhysicalDeviceProperties = 824B
        var di: u32 = 0u32;
        while di < pd_count {
            var props: [u64; 103] = [0u64; 103];
            var p_pp = p_pd_props;
            trust {
                let f = (p_pp.^&.cast.<fn(c_handle, u64~&) -> ()>()).*;
                f(pds[i64(di)], props[0].~&);
            }
            let dtype = r_u32(props[0..103]^, 16);
            let score = if dtype == 2u32 { 40 }
                else if dtype == 1u32 { 30 }
                else if dtype == 3u32 { 20 }
                else if dtype == 4u32 { 10 }
                else { 5 };
            if score > best_score {
                best_score = score;
                best_idx = i64(di);
                var w: i64 = 0;
                while w < 103 {
                    best_props[w] = props[w];
                    w += 1;
                }
            }
            di += 1u32;
        }
        h.phys_dev = pds[best_idx];

        // Extract honest adapter info
        h.adapter.api_version = r_u32(best_props[0..103]^, 0);
        h.adapter.driver_version = r_u32(best_props[0..103]^, 4);
        h.adapter.vendor_id = r_u32(best_props[0..103]^, 8);
        h.adapter.device_id = r_u32(best_props[0..103]^, 12);
        h.adapter.device_type = r_u32(best_props[0..103]^, 16);
        h.adapter.is_hardware_gpu = h.adapter.device_type == 1u32 || h.adapter.device_type == 2u32;
        var ni: i64 = 0;
        while ni < 256 {
            let b = r_u8(best_props[0..103]^, 20 + ni);
            if b == 0u8 { break; }
            h.adapter.device_name.push(b);
            ni += 1;
        }

        // Query memory properties (520B)
        var p_pm = p_pd_mem;
        trust {
            let f = (p_pm.^&.cast.<fn(c_handle, u64~&) -> ()>()).*;
            f(h.phys_dev, h.mem_props.words[0].~&);
        }

        // Find graphics queue family
        var qf_count: u32 = 0u32;
        var p_pq = p_pd_qfp;
        trust {
            let f = (p_pq.^&.cast.<fn(c_handle, u32~&, c_handle) -> ()>()).*;
            f(h.phys_dev, qf_count.~&, c_null());
        }
        if qf_count == 0u32 { h.destroy(); return h; }
        if qf_count > 16u32 { qf_count = 16u32; }
        var qfps: [u64; 48] = [0u64; 48]; // 16 * 24B = 384B = 48 u64s
        trust {
            let f = (p_pq.^&.cast.<fn(c_handle, u32~&, u64~&) -> ()>()).*;
            f(h.phys_dev, qf_count.~&, qfps[0].~&);
        }
        var found_qf = false;
        var qi: u32 = 0u32;
        while qi < qf_count {
            let qflags = r_u32(qfps[0..48]^, i64(qi) * 24);
            let qcnt = r_u32(qfps[0..48]^, i64(qi) * 24 + 4);
            if (qflags & 1u32) != 0u32 && qcnt > 0u32 {
                h.queue_family = qi;
                found_qf = true;
                break;
            }
            qi += 1u32;
        }
        if !found_qf { h.destroy(); return h; }

        // Create VkDevice (owned EXCLUSIVELY by host!)
        var prio: [u64; 1] = [0u64; 1];
        w_f32(prio[0..1]~, 0, 1.0f32);
        var dqci: [u64; 5] = [0u64; 5]; // VkDeviceQueueCreateInfo = 40B
        w_u32(dqci[0..5]~, 0, 2u32);
        w_u32(dqci[0..5]~, 20, h.queue_family);
        w_u32(dqci[0..5]~, 24, 1u32);
        w_u64(dqci[0..5]~, 32, u64_buf_addr(prio[0..1]^));

        var dci: [u64; 9] = [0u64; 9]; // VkDeviceCreateInfo = 72B
        w_u32(dci[0..9]~, 0, 3u32);
        w_u32(dci[0..9]~, 20, 1u32);
        w_u64(dci[0..9]~, 24, u64_buf_addr(dqci[0..5]^));

        var dev_rc: i32 = -1;
        var p_cd = p_create_dev;
        trust {
            let f = (p_cd.^&.cast.<fn(c_handle, u64^&, c_handle, c_handle~&) -> i32>()).*;
            dev_rc = f(h.phys_dev, dci[0..9][0].^&, c_null(), h.device.~&);
        }
        if dev_rc != 0 || h.device == c_null() { h.destroy(); return h; }

        // Load device dispatch tables
        h.dt = VkZuiDeviceTable.load(h.p_get_dev_proc, h.device);
        h.p_destroy_device = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkDestroyDevice");
        let p_get_queue = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkGetDeviceQueue");
        h.p_device_wait_idle = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkDeviceWaitIdle");
        h.p_create_cmd_pool = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkCreateCommandPool");
        h.p_destroy_cmd_pool = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkDestroyCommandPool");
        h.p_alloc_cmd_bufs = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkAllocateCommandBuffers");
        h.p_reset_cmd_buf = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkResetCommandBuffer");
        h.p_begin_cmd_buf = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkBeginCommandBuffer");
        h.p_end_cmd_buf = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkEndCommandBuffer");
        h.p_queue_submit = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkQueueSubmit");
        h.p_create_fence = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkCreateFence");
        h.p_destroy_fence = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkDestroyFence");
        h.p_wait_for_fences = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkWaitForFences");
        h.p_reset_fences = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkResetFences");
        h.p_create_render_pass = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkCreateRenderPass");
        h.p_destroy_render_pass = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkDestroyRenderPass");
        h.p_create_framebuffer = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkCreateFramebuffer");
        h.p_destroy_framebuffer = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkDestroyFramebuffer");
        h.p_cmd_begin_render_pass = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkCmdBeginRenderPass");
        h.p_cmd_end_render_pass = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkCmdEndRenderPass");
        h.p_cmd_copy_img_to_buf = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkCmdCopyImageToBuffer");

        if !h.dt.is_valid() || p_get_queue == c_null() || h.p_queue_submit == c_null() {
            h.destroy();
            return h;
        }

        var p_gq = p_get_queue;
        trust {
            let f = (p_gq.^&.cast.<fn(c_handle, u32, u32, c_handle~&) -> ()>()).*;
            f(h.device, h.queue_family, 0u32, h.queue.~&);
        }

        // Command pool + command buffer + fence
        var cpci: [u64; 3] = [0u64; 3]; // VkCommandPoolCreateInfo = 24B
        w_u32(cpci[0..3]~, 0, 39u32);
        w_u32(cpci[0..3]~, 16, 2u32);   // RESET_COMMAND_BUFFER_BIT
        w_u32(cpci[0..3]~, 20, h.queue_family);
        if vk_call_create_obj(h.p_create_cmd_pool, h.device, cpci[0..3]^, h.cmd_pool~) != 0 {
            h.destroy();
            return h;
        }

        var cbai: [u64; 4] = [0u64; 4]; // VkCommandBufferAllocateInfo = 32B
        w_u32(cbai[0..4]~, 0, 40u32);
        w_u64(cbai[0..4]~, 16, h.cmd_pool);
        w_u32(cbai[0..4]~, 24, 0u32);   // PRIMARY
        w_u32(cbai[0..4]~, 28, 1u32);
        var alloc_rc: i32 = -1;
        var p_ac = h.p_alloc_cmd_bufs;
        trust {
            let f = (p_ac.^&.cast.<fn(c_handle, u64^&, c_handle~&) -> i32>()).*;
            alloc_rc = f(h.device, cbai[0..4][0].^&, h.cmd_buf.~&);
        }
        if alloc_rc != 0 || h.cmd_buf == c_null() { h.destroy(); return h; }

        var fci: [u64; 3] = [0u64; 3]; // VkFenceCreateInfo = 24B
        w_u32(fci[0..3]~, 0, 8u32);
        if vk_call_create_obj(h.p_create_fence, h.device, fci[0..3]^, h.fence~) != 0 {
            h.destroy();
            return h;
        }

        // Offscreen RGBA8_UNORM color target image + view + render pass + framebuffer + readback buffer
        var cici: [u64; 11] = [0u64; 11];
        w_u32(cici[0..11]~, 0, 14u32);
        w_u32(cici[0..11]~, 20, 1u32); // 2D
        w_u32(cici[0..11]~, 24, h.color_format);
        w_u32(cici[0..11]~, 28, width);
        w_u32(cici[0..11]~, 32, height);
        w_u32(cici[0..11]~, 36, 1u32);
        w_u32(cici[0..11]~, 40, 1u32);
        w_u32(cici[0..11]~, 44, 1u32);
        w_u32(cici[0..11]~, 48, 1u32);
        w_u32(cici[0..11]~, 52, 0u32);  // OPTIMAL
        w_u32(cici[0..11]~, 56, 17u32); // COLOR_ATTACHMENT (16) | TRANSFER_SRC (1)
        w_u32(cici[0..11]~, 60, 0u32);
        w_u32(cici[0..11]~, 80, 0u32);  // UNDEFINED
        if vk_call_create_obj(h.dt.p_create_image, h.device, cici[0..11]^, h.color_image~) != 0 {
            h.destroy();
            return h;
        }

        var creqs: [u64; 3] = [0u64; 3];
        vk_call_get_mem_reqs(h.dt.p_get_img_mem_reqs, h.device, h.color_image, creqs[0..3]~);
        let cmem_size = r_u64(creqs[0..3]^, 0);
        let ctype_bits = r_u32(creqs[0..3]^, 16);
        var cmem_idx = h.mem_props.find_memory_type(ctype_bits, 1u32);
        if cmem_idx < 0 { cmem_idx = h.mem_props.find_memory_type(ctype_bits, 0u32); }
        if cmem_idx < 0 { h.destroy(); return h; }
        var cmai: [u64; 4] = [0u64; 4];
        w_u32(cmai[0..4]~, 0, 5u32);
        w_u64(cmai[0..4]~, 16, cmem_size);
        w_u32(cmai[0..4]~, 24, u32(cmem_idx));
        if vk_call_create_obj(h.dt.p_alloc_memory, h.device, cmai[0..4]^, h.color_mem~) != 0 {
            h.destroy();
            return h;
        }
        if vk_call_bind_mem(h.dt.p_bind_img_mem, h.device, h.color_image, h.color_mem, 0u64) != 0 {
            h.destroy();
            return h;
        }

        var civci: [u64; 10] = [0u64; 10];
        w_u32(civci[0..10]~, 0, 15u32);
        w_u64(civci[0..10]~, 24, h.color_image);
        w_u32(civci[0..10]~, 32, 1u32);
        w_u32(civci[0..10]~, 36, h.color_format);
        w_u32(civci[0..10]~, 56, 1u32);
        w_u32(civci[0..10]~, 64, 1u32);
        w_u32(civci[0..10]~, 72, 1u32);
        if vk_call_create_obj(h.dt.p_create_image_view, h.device, civci[0..10]^, h.color_view~) != 0 {
            h.destroy();
            return h;
        }

        // RenderPass: 1 color attachment (CLEAR on load, STORE on store, finalLayout = TRANSFER_SRC_OPTIMAL)
        var att: [u64; 5] = [0u64; 5]; // VkAttachmentDescription = 36B
        w_u32(att[0..5]~, 4, h.color_format);
        w_u32(att[0..5]~, 8, 1u32);  // SAMPLE_COUNT_1_BIT
        w_u32(att[0..5]~, 12, 1u32); // LOAD_OP_CLEAR
        w_u32(att[0..5]~, 16, 0u32); // STORE_OP_STORE
        w_u32(att[0..5]~, 20, 2u32); // stencil DONT_CARE
        w_u32(att[0..5]~, 24, 1u32); // stencil DONT_CARE
        w_u32(att[0..5]~, 28, 0u32); // initialLayout = UNDEFINED
        w_u32(att[0..5]~, 32, 6u32); // finalLayout = TRANSFER_SRC_OPTIMAL

        var aref: [u64; 1] = [0u64; 1]; // VkAttachmentReference = 8B
        w_u32(aref[0..1]~, 0, 0u32);
        w_u32(aref[0..1]~, 4, 2u32); // COLOR_ATTACHMENT_OPTIMAL

        var subpass: [u64; 9] = [0u64; 9]; // VkSubpassDescription = 72B
        w_u32(subpass[0..9]~, 4, 0u32);    // GRAPHICS
        w_u32(subpass[0..9]~, 24, 1u32);
        w_u64(subpass[0..9]~, 32, u64_buf_addr(aref[0..1]^));

        var dep: [u64; 4] = [0u64; 4]; // VkSubpassDependency = 28B
        w_u32(dep[0..4]~, 0, 0u32);          // srcSubpass = 0
        w_u32(dep[0..4]~, 4, 4294967295u32); // dstSubpass = EXTERNAL
        w_u32(dep[0..4]~, 8, 1024u32);       // COLOR_ATTACHMENT_OUTPUT
        w_u32(dep[0..4]~, 12, 4096u32);      // TRANSFER
        w_u32(dep[0..4]~, 16, 256u32);       // COLOR_ATTACHMENT_WRITE
        w_u32(dep[0..4]~, 20, 2048u32);      // TRANSFER_READ

        var rpci: [u64; 8] = [0u64; 8]; // VkRenderPassCreateInfo = 64B
        w_u32(rpci[0..8]~, 0, 38u32);
        w_u32(rpci[0..8]~, 20, 1u32); w_u64(rpci[0..8]~, 24, u64_buf_addr(att[0..5]^));
        w_u32(rpci[0..8]~, 32, 1u32); w_u64(rpci[0..8]~, 40, u64_buf_addr(subpass[0..9]^));
        w_u32(rpci[0..8]~, 48, 1u32); w_u64(rpci[0..8]~, 56, u64_buf_addr(dep[0..4]^));
        if vk_call_create_obj(h.p_create_render_pass, h.device, rpci[0..8]^, h.render_pass~) != 0 {
            h.destroy();
            return h;
        }

        var cv_arr: [u64; 1] = [h.color_view];
        var fbci: [u64; 8] = [0u64; 8]; // VkFramebufferCreateInfo = 64B
        w_u32(fbci[0..8]~, 0, 37u32);
        w_u64(fbci[0..8]~, 24, h.render_pass);
        w_u32(fbci[0..8]~, 32, 1u32);
        w_u64(fbci[0..8]~, 40, u64_buf_addr(cv_arr[0..1]^));
        w_u32(fbci[0..8]~, 48, width);
        w_u32(fbci[0..8]~, 52, height);
        w_u32(fbci[0..8]~, 56, 1u32);
        if vk_call_create_obj(h.p_create_framebuffer, h.device, fbci[0..8]^, h.framebuffer~) != 0 {
            h.destroy();
            return h;
        }

        let rb_bytes = u64(width) * u64(height) * 4u64;
        h.readback_buf = create_host_visible_buffer(h.dt^, h.device, h.mem_props^, rb_bytes, 2u32); // TRANSFER_DST
        if h.readback_buf.buf == 0u64 { h.destroy(); return h; }

        // Build host's own 3D scene pipeline & vertex buffer
        let resolved_dir = resolve_shader_dir(shader_dir);
        if !build_host_3d_pipeline(
            h.dt^, h.device, h.render_pass, resolved_dir.as_slice(),
            h.host_3d_layout~, h.host_3d_pipeline~
        ) {
            h.destroy();
            return h;
        }
        h.host_3d_vbuf = create_host_visible_buffer(h.dt^, h.device, h.mem_props^, 4096u64, 128u32);
        if h.host_3d_vbuf.buf == 0u64 { h.destroy(); return h; }

        // Populate host 3D scene geometry:
        //   Vertices 0..6 (2 triangles): Background 3D floor quad + vibrant green/emerald mountain prism
        //   Vertices 6..9 (1 triangle):  Background 3D large emerald/teal triangle across viewport center
        //   Vertices 9..12 (1 triangle): Foreground 3D gold marker drawn AFTER ZUI HUD returns!
        var verts: Vec<u8> = Vec.new();
        // Background 3D floor quad (bottom half, rich teal-blue 3D ground)
        push_3d_vertex(verts~, -0.92f32, 0.25f32, 0.5f32,  0.10f32, 0.45f32, 0.52f32, 1.0f32);
        push_3d_vertex(verts~,  0.92f32, 0.25f32, 0.5f32,  0.12f32, 0.52f32, 0.48f32, 1.0f32);
        push_3d_vertex(verts~,  0.92f32, 0.90f32, 0.5f32,  0.08f32, 0.30f32, 0.38f32, 1.0f32);
        push_3d_vertex(verts~, -0.92f32, 0.25f32, 0.5f32,  0.10f32, 0.45f32, 0.52f32, 1.0f32);
        push_3d_vertex(verts~,  0.92f32, 0.90f32, 0.5f32,  0.08f32, 0.30f32, 0.38f32, 1.0f32);
        push_3d_vertex(verts~, -0.92f32, 0.90f32, 0.5f32,  0.08f32, 0.30f32, 0.38f32, 1.0f32);

        // Background 3D hero prism triangle (bright emerald/cyan/amber spanning left-to-right & behind HUD!)
        push_3d_vertex(verts~,  0.00f32, -0.82f32, 0.3f32,  0.15f32, 0.92f32, 0.45f32, 1.0f32);
        push_3d_vertex(verts~,  0.86f32,  0.70f32, 0.3f32,  0.10f32, 0.85f32, 0.55f32, 1.0f32);
        push_3d_vertex(verts~, -0.86f32,  0.70f32, 0.3f32,  0.20f32, 0.88f32, 0.40f32, 1.0f32);

        // Foreground 3D marker triangle (bright gold [1.0, 0.84, 0.08] in bottom-right region, drawn AFTER ZUI HUD!)
        push_3d_vertex(verts~,  0.62f32,  0.18f32, 0.1f32,  1.00f32, 0.84f32, 0.08f32, 1.0f32);
        push_3d_vertex(verts~,  0.92f32,  0.86f32, 0.1f32,  1.00f32, 0.84f32, 0.08f32, 1.0f32);
        push_3d_vertex(verts~,  0.32f32,  0.86f32, 0.1f32,  1.00f32, 0.84f32, 0.08f32, 1.0f32);

        copy_bytes_to_mapped(h.host_3d_vbuf.mapped, 0usize, verts.as_slice());

        h.ready = true;
        return h;
    }

    pub fn create_borrowed_zui_renderer(self~, shader_dir: [u8]^) -> ZuiVulkanRenderer {
        let rid = self.next_renderer_id;
        self.next_renderer_id = self.next_renderer_id +% 1u64;
        if self.next_renderer_id == 0u64 {
            self.next_renderer_id = 1u64;
        }
        return ZuiVulkanRenderer.init_borrowed_with_id(
            self.p_get_dev_proc,
            self.device,
            self.mem_props,
            self.render_pass,
            self.color_format,
            shader_dir,
            rid
        );
    }

    pub fn begin_prepass_cmd_buf(self~) -> c_handle {
        if !self.ready || !self.begin_cmd() {
            return c_null();
        }
        return self.cmd_buf;
    }

    pub fn end_prepass_cmd_buf(self~) -> bool {
        if !self.ready || self.cmd_buf == c_null() || self.p_end_cmd_buf == c_null() {
            return false;
        }
        var p_ec = self.p_end_cmd_buf;
        var rc: i32 = -1;
        trust {
            let f = (p_ec.^&.cast.<fn(c_handle) -> i32>()).*;
            rc = f(self.cmd_buf);
        }
        return rc == 0;
    }

    pub fn wait_device_idle(self~) -> bool {
        if self.device == c_null() || self.p_device_wait_idle == c_null() {
            return false;
        }
        var p_wi = self.p_device_wait_idle;
        var rc: i32 = -1;
        trust {
            let f = (p_wi.^&.cast.<fn(c_handle) -> i32>()).*;
            rc = f(self.device);
        }
        return rc == 0;
    }

    // Handles `vkWaitForFences` failure safely: calls `vkDeviceWaitIdle` before allowing
    // any GPU buffer reclamation or destruction; if `vkDeviceWaitIdle` fails, marks both
    // renderer and host so in-use buffers/images are NOT destroyed while still device-referenced.
    pub fn handle_wait_for_fences_failure(
        self~,
        zui: ZuiVulkanRenderer~,
        lease: GpuFrameLease
    ) -> bool {
        if self.wait_device_idle() {
            let _ = zui.on_host_fence_completed(lease);
            return true;
        }
        zui.mark_device_wait_failed();
        self.device_idle_failed = true;
        return false;
    }

    fn begin_cmd(self~) -> bool {
        var p_rc = self.p_reset_cmd_buf;
        var rc: i32 = -1;
        trust {
            let f = (p_rc.^&.cast.<fn(c_handle, u32) -> i32>()).*;
            rc = f(self.cmd_buf, 0u32);
        }
        if rc != 0 { return false; }

        var cbbi: [u64; 4] = [0u64; 4]; // VkCommandBufferBeginInfo = 32B
        w_u32(cbbi[0..4]~, 0, 42u32);
        w_u32(cbbi[0..4]~, 16, 1u32);   // ONE_TIME_SUBMIT_BIT
        var p_bc = self.p_begin_cmd_buf;
        trust {
            let f = (p_bc.^&.cast.<fn(c_handle, u64^&) -> i32>()).*;
            rc = f(self.cmd_buf, cbbi[0..4][0].^&);
        }
        return rc == 0;
    }

    fn begin_render_pass(self~, clear_r: f32, clear_g: f32, clear_b: f32, clear_a: f32) {
        var clear_val: [u64; 2] = [0u64; 2]; // VkClearValue = 16B
        w_f32(clear_val[0..2]~, 0, clear_r);
        w_f32(clear_val[0..2]~, 4, clear_g);
        w_f32(clear_val[0..2]~, 8, clear_b);
        w_f32(clear_val[0..2]~, 12, clear_a);

        var rpbi: [u64; 8] = [0u64; 8]; // VkRenderPassBeginInfo = 64B
        w_u32(rpbi[0..8]~, 0, 43u32);
        w_u64(rpbi[0..8]~, 16, self.render_pass);
        w_u64(rpbi[0..8]~, 24, self.framebuffer);
        w_i32(rpbi[0..8]~, 32, 0);
        w_i32(rpbi[0..8]~, 36, 0);
        w_u32(rpbi[0..8]~, 40, self.width);
        w_u32(rpbi[0..8]~, 44, self.height);
        w_u32(rpbi[0..8]~, 48, 1u32);
        w_u64(rpbi[0..8]~, 56, u64_buf_addr(clear_val[0..2]^));

        var p_brp = self.p_cmd_begin_render_pass;
        trust {
            let f = (p_brp.^&.cast.<fn(c_handle, u64^&, u32) -> ()>()).*;
            f(self.cmd_buf, rpbi[0..8][0].^&, 0u32); // VK_SUBPASS_CONTENTS_INLINE
        }
    }

    fn draw_host_3d_range(self~, first_vertex: u32, vertex_count: u32) {
        var vp: [u64; 3] = [0u64; 3];
        w_f32(vp[0..3]~, 8, f32(self.width));
        w_f32(vp[0..3]~, 12, f32(self.height));
        w_f32(vp[0..3]~, 20, 1.0f32);
        vk_call_cmd_set_viewport(self.dt.p_cmd_set_viewport, self.cmd_buf, vp[0..3]^);

        var sc: [u64; 2] = [0u64; 2];
        w_u32(sc[0..2]~, 8, self.width);
        w_u32(sc[0..2]~, 12, self.height);
        vk_call_cmd_set_scissor(self.dt.p_cmd_set_scissor, self.cmd_buf, sc[0..2]^);

        // Identity 4x4 MVP matrix (64B)
        var mvp: [u64; 8] = [0u64; 8];
        w_f32(mvp[0..8]~, 0, 1.0f32);
        w_f32(mvp[0..8]~, 20, 1.0f32);
        w_f32(mvp[0..8]~, 40, 1.0f32);
        w_f32(mvp[0..8]~, 60, 1.0f32);

        vk_call_cmd_bind_pipeline(self.dt.p_cmd_bind_pipeline, self.cmd_buf, 0u32, self.host_3d_pipeline);
        vk_call_cmd_push_constants(self.dt.p_cmd_push_constants, self.cmd_buf, self.host_3d_layout, 1u32, 0u32, 64u32, mvp[0..8]^);
        vk_call_cmd_bind_vertex_buf(self.dt.p_cmd_bind_vertex_bufs, self.cmd_buf, self.host_3d_vbuf.buf, 0u64);
        vk_call_cmd_draw(self.dt.p_cmd_draw, self.cmd_buf, vertex_count, 1u32, first_vertex, 0u32);
    }

    fn end_pass_copy_submit_and_wait(self~, zui: ZuiVulkanRenderer~, lease: GpuFrameLease) -> bool {
        var p_erp = self.p_cmd_end_render_pass;
        trust {
            let f = (p_erp.^&.cast.<fn(c_handle) -> ()>()).*;
            f(self.cmd_buf);
        }

        // Copy rendered color target (already in TRANSFER_SRC_OPTIMAL from render pass finalLayout) -> host readback buffer
        var region: [u64; 7] = [0u64; 7];
        w_u64(region[0..7]~, 0, 0u64);
        w_u32(region[0..7]~, 16, 1u32); // COLOR
        w_u32(region[0..7]~, 28, 1u32); // layerCount = 1
        w_u32(region[0..7]~, 44, self.width);
        w_u32(region[0..7]~, 48, self.height);
        w_u32(region[0..7]~, 52, 1u32);
        vk_call_cmd_copy_img_to_buf(
            self.p_cmd_copy_img_to_buf,
            self.cmd_buf,
            self.color_image,
            6u32, // TRANSFER_SRC_OPTIMAL
            self.readback_buf.buf,
            region[0..7]^
        );

        var p_ec = self.p_end_cmd_buf;
        var rc: i32 = -1;
        trust {
            let f = (p_ec.^&.cast.<fn(c_handle) -> i32>()).*;
            rc = f(self.cmd_buf);
        }
        if rc != 0 {
            let _ = zui.on_submit_failed(lease);
            return false;
        }

        // Reset fence
        var fen: u64 = self.fence;
        var p_rf = self.p_reset_fences;
        trust {
            let f = (p_rf.^&.cast.<fn(c_handle, u32, u64^&) -> i32>()).*;
            rc = f(self.device, 1u32, fen.^&);
        }
        if rc != 0 {
            let _ = zui.on_submit_failed(lease);
            return false;
        }

        // Host performs the SINGLE vkQueueSubmit FIRST; ONLY transition slot Reserved -> InFlight on VK_SUCCESS!
        var cb_arr: [u64; 1] = [c_handle_to_u64(self.cmd_buf)];
        var si: [u64; 9] = [0u64; 9]; // VkSubmitInfo = 72B
        w_u32(si[0..9]~, 0, 4u32);    // VK_STRUCTURE_TYPE_SUBMIT_INFO
        w_u32(si[0..9]~, 40, 1u32);   // commandBufferCount = 1
        w_u64(si[0..9]~, 48, u64_buf_addr(cb_arr[0..1]^));

        var p_qs = self.p_queue_submit;
        trust {
            let f = (p_qs.^&.cast.<fn(c_handle, u32, u64^&, u64) -> i32>()).*;
            rc = f(self.queue, 1u32, si[0..9][0].^&, self.fence);
        }
        if rc != 0 {
            let _ = zui.on_submit_failed(lease);
            return false;
        }
        self.host_queue_submits += 1u64;

        // Notify ZUI ONLY AFTER vkQueueSubmit succeeds (moves upload slot Reserved -> InFlight)
        if !zui.mark_frame_submitted(lease) {
            let _ = self.handle_wait_for_fences_failure(zui, lease);
            return false;
        }

        // Wait for real GPU fence completion (timeout = 10 seconds)
        var p_wf = self.p_wait_for_fences;
        trust {
            let f = (p_wf.^&.cast.<fn(c_handle, u32, u64^&, u32, u64) -> i32>()).*;
            rc = f(self.device, 1u32, fen.^&, 1u32, 10000000000u64);
        }
        if rc != 0 {
            let _ = self.handle_wait_for_fences_failure(zui, lease);
            return false;
        }

        // Notify ZUI AFTER GPU fence completes -> commits PendingUpload glyphs, unlocks staging, & reclaims slot!
        return zui.on_host_fence_completed(lease);
    }

    pub fn readback_rgba(self^) -> Vec<u8> {
        let total = i64(self.width) * i64(self.height) * 4;
        return copy_mapped_to_vec(self.readback_buf.mapped, total);
    }

    pub fn cmd_buf_handle(self^) -> c_handle {
        return self.cmd_buf;
    }

    pub fn begin_frame_cmd(self~) -> bool {
        if !self.ready { return false; }
        return self.begin_cmd();
    }

    pub fn begin_clear_render_pass(self~, clear_r: f32, clear_g: f32, clear_b: f32, clear_a: f32) {
        self.begin_render_pass(clear_r, clear_g, clear_b, clear_a);
    }

    pub fn finish_pass_copy_submit_and_wait(self~, zui: ZuiVulkanRenderer~, lease: GpuFrameLease) -> bool {
        return self.end_pass_copy_submit_and_wait(zui, lease);
    }

    pub fn destroy(self~) {
        if self.device != c_null() {
            if self.device_idle_failed || !self.wait_device_idle() {
                // Device idle could not be confirmed: refuse to destroy potentially in-use GPU buffers/images!
                self.device_idle_failed = true;
                self.destroy_skipped_in_flight = true;
                self.ready = false;
                return;
            }
            destroy_buffer_alloc(self.dt^, self.device, self.host_3d_vbuf~);
            destroy_buffer_alloc(self.dt^, self.device, self.readback_buf~);
            vk_call_destroy_obj(self.dt.p_destroy_pipeline, self.device, self.host_3d_pipeline);
            self.host_3d_pipeline = 0u64;
            vk_call_destroy_obj(self.dt.p_destroy_pipeline_layout, self.device, self.host_3d_layout);
            self.host_3d_layout = 0u64;
            vk_call_destroy_obj(self.p_destroy_framebuffer, self.device, self.framebuffer);
            self.framebuffer = 0u64;
            vk_call_destroy_obj(self.p_destroy_render_pass, self.device, self.render_pass);
            self.render_pass = 0u64;
            vk_call_destroy_obj(self.dt.p_destroy_image_view, self.device, self.color_view);
            self.color_view = 0u64;
            vk_call_destroy_obj(self.dt.p_destroy_image, self.device, self.color_image);
            self.color_image = 0u64;
            vk_call_destroy_obj(self.dt.p_free_memory, self.device, self.color_mem);
            self.color_mem = 0u64;
            vk_call_destroy_obj(self.p_destroy_fence, self.device, self.fence);
            self.fence = 0u64;
            vk_call_destroy_obj(self.p_destroy_cmd_pool, self.device, self.cmd_pool);
            self.cmd_pool = 0u64;
            if self.p_destroy_device != c_null() {
                var p_dd = self.p_destroy_device;
                trust {
                    let f = (p_dd.^&.cast.<fn(c_handle, c_handle) -> ()>()).*;
                    f(self.device, c_null());
                }
            }
            self.device = c_null();
        }
        if self.instance != c_null() && self.p_destroy_instance != c_null() {
            var p_di = self.p_destroy_instance;
            trust {
                let f = (p_di.^&.cast.<fn(c_handle, c_handle) -> ()>()).*;
                f(self.instance, c_null());
            }
            self.instance = c_null();
        }
        if self.vk_lib != c_null() {
            trust { let _ = dlclose(self.vk_lib); }
            self.vk_lib = c_null();
        }
        self.ready = false;
    }
}

// ============================================================================
// Part 7: Complete End-to-End Real Vulkan Execution Modes (Mode 1 & Mode 2)
// ============================================================================

fn build_mode1_batch_draw_list(fonts: zui_text.FontRegistry~) -> zui_2d.DrawList {
    var dl = zui_2d.DrawList.new();

    // 1. Clipped rounded rectangle: clip = (40, 40, 140, 100), rect = (16, 16, 220, 160)
    //    Pixels inside (40..180, 40..140) are coral orange; pixels outside clip (e.g. (24, 24), (200, 90))
    //    MUST remain untouched background navy!
    dl.push_clip(zui_abi.RectF.new(40.0, 40.0, 140.0, 100.0), zui_abi.CornerRadiiF.zero());
    let coral = zui_abi.LinearRgba.from_straight(0.95f32, 0.36f32, 0.18f32, 1.0f32);
    dl.fill_rect(zui_abi.RectF.new(16.0, 16.0, 220.0, 160.0), zui_abi.CornerRadiiF.all(14.0), coral);
    // Crisp border inside clip
    let cream = zui_abi.LinearRgba.from_straight(1.0f32, 0.94f32, 0.86f32, 0.9f32);
    dl.stroke_rect(zui_abi.RectF.new(48.0, 48.0, 124.0, 84.0), zui_abi.CornerRadiiF.all(10.0), 2.5, cream);
    dl.pop_clip();

    // 2. Semi-transparent premultiplied rounded rect over opaque teal card:
    //    Teal card: (220, 40, 180, 120), RGBA = (0.0, 0.65, 0.72, 1.0)
    //    Overlapping 50%-alpha magenta/rose: (260, 70, 180, 110), straight (0.94, 0.24, 0.48, 0.50)
    let teal = zui_abi.LinearRgba.from_straight(0.0f32, 0.65f32, 0.72f32, 1.0f32);
    dl.fill_rect(zui_abi.RectF.new(220.0, 40.0, 180.0, 120.0), zui_abi.CornerRadiiF.all(12.0), teal);
    let semi_rose = zui_abi.LinearRgba.from_straight(0.94f32, 0.24f32, 0.48f32, 0.50f32);
    dl.fill_rect(zui_abi.RectF.new(260.0, 70.0, 180.0, 110.0), zui_abi.CornerRadiiF.all(14.0), semi_rose);

    // 3. Dark caption pill + real prepared FreeType glyph atlas text ("ZUI VK 1.3 GPU")
    let pill_bg = zui_abi.LinearRgba.from_straight(0.11f32, 0.16f32, 0.28f32, 0.92f32);
    dl.fill_rect(zui_abi.RectF.new(40.0, 200.0, 400.0, 80.0), zui_abi.CornerRadiiF.all(12.0), pill_bg);
    let text_white = zui_abi.LinearRgba.from_straight(0.96f32, 0.98f32, 1.0f32, 1.0f32);
    append_shaped_text_to_draw_list(dl~, fonts, "ZUI VK 1.3 GPU", 58.0, 224.0, 30.0, text_white);

    // 4. One deliberate unprepared/missing glyph (mask NOT in atlas) to verify explicit degradation
    var missing_arr: Vec<zui_abi.PlacedGlyph> = Vec.new();
    missing_arr.push(zui_abi.PlacedGlyph {
        font: zui_abi.FontFaceId.new(999u64, 1u64),
        glyph_id: 99999u32,
        codepoint: 0x2605u32,
        x: 0.0,
        y: 0.0,
        advance: 18.0,
        byte_start: 0,
        byte_end: 3,
        font_size_px: 24.0f32,
    });
    let amber = zui_abi.LinearRgba.from_straight(1.0f32, 0.78f32, 0.20f32, 1.0f32);
    dl.append_glyph_run(zui_abi.PointF.new(404.0, 250.0), missing_arr.as_slice(), amber);

    return dl;
}

fn build_mode2_hud_draw_list(fonts: zui_text.FontRegistry~) -> zui_2d.DrawList {
    var dl = zui_2d.DrawList.new();

    // 1. Semi-transparent HUD panel over the 3D emerald scene (leaves left/right/bottom 3D scene visible
    //    AND blends translucently over center-top 3D triangle!)
    let hud_glass = zui_abi.LinearRgba.from_straight(0.06f32, 0.09f32, 0.18f32, 0.58f32);
    dl.fill_rect(zui_abi.RectF.new(32.0, 24.0, 300.0, 136.0), zui_abi.CornerRadiiF.all(14.0), hud_glass);
    let hud_border = zui_abi.LinearRgba.from_straight(0.32f32, 0.86f32, 1.0f32, 0.85f32);
    dl.stroke_rect(zui_abi.RectF.new(32.0, 24.0, 300.0, 136.0), zui_abi.CornerRadiiF.all(14.0), 2.0, hud_border);

    // 2. Clipped HUD telemetry bar (clip=(48, 114, 150, 26), bar width=260 extends far beyond clip!)
    let bar_track = zui_abi.LinearRgba.from_straight(0.15f32, 0.20f32, 0.30f32, 0.85f32);
    dl.fill_rect(zui_abi.RectF.new(48.0, 114.0, 260.0, 26.0), zui_abi.CornerRadiiF.all(6.0), bar_track);
    dl.push_clip(zui_abi.RectF.new(48.0, 114.0, 150.0, 26.0), zui_abi.CornerRadiiF.zero());
    let bar_fill = zui_abi.LinearRgba.from_straight(0.14f32, 0.82f32, 0.96f32, 0.95f32);
    dl.fill_rect(zui_abi.RectF.new(48.0, 114.0, 260.0, 26.0), zui_abi.CornerRadiiF.all(6.0), bar_fill);
    dl.pop_clip();

    // 3. Prepared FreeType glyph atlas HUD text ("HUD 3D PASS")
    let hud_text = zui_abi.LinearRgba.from_straight(0.98f32, 0.99f32, 1.0f32, 1.0f32);
    append_shaped_text_to_draw_list(dl~, fonts, "HUD 3D PASS", 50.0, 44.0, 26.0, hud_text);

    return dl;
}

fn clone_adapter_info(a: VulkanAdapterInfo^) -> VulkanAdapterInfo {
    return VulkanAdapterInfo {
        device_name: clone_bytes(a.device_name.as_slice()),
        device_type: a.device_type,
        is_hardware_gpu: a.is_hardware_gpu,
        api_version: a.api_version,
        driver_version: a.driver_version,
        vendor_id: a.vendor_id,
        device_id: a.device_id,
    };
}

// Mode 1: Standalone Device Batch Draw (Cold Frame 1 + Steady-State Frame 2)
pub fn run_standalone_batch_draw(shader_dir: [u8]^, width: u32, height: u32) -> GpuRenderResult {
    var host = VulkanHostHarness.create(width, height, shader_dir);
    if !host.ready {
        host.destroy();
        return GpuRenderResult.failed(1);
    }

    var fonts = create_linux_font_registry();
    let ft_active = fonts.has_freetype();
    let dl = build_mode1_batch_draw_list(fonts~);

    let root = zui_abi.RootId.new(1u64, 1u64);
    let surf = zui_abi.SurfaceId.new(1u64, 1u64);
    let dev_id = zui_abi.DeviceId.new(1u64, 1u64);
    var dev_state = zui_gfx.DeviceState.new(dev_id);
    dev_state.attach_surface(surf);

    let vp = zui_abi.RectF.new(0.0, 0.0, f64(width), f64(height));
    let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
    let opts = zui_gfx.PrepareOptions.standalone_window(root, surf, dev_id, vp, 1.0);
    let pf = zui_gfx.prepare_frame(dl^, no_uploads.as_slice(), opts);
    if !zui_gfx.prepared_status_eq(pf.status, zui_gfx.PreparedStatus.Ready) {
        host.destroy();
        return GpuRenderResult.failed(2);
    }

    // Frame 1 (Cold: includes pipeline creation + prepass atlas upload + GPU execution)
    let f1_t0 = monotonic_now_ns();
    var zui = host.create_borrowed_zui_renderer(shader_dir);
    if !zui.initialized {
        zui.destroy();
        host.destroy();
        return GpuRenderResult.failed(3);
    }

    let gpu_batches = zui_gfx.prepare_gpu_batches_from_draw_list(
        dl^,
        f64(width),
        f64(height),
        1.0,
        zui.max_rect_instances_per_slot,
        zui.max_glyph_instances_per_slot
    );
    if !gpu_batches.valid {
        zui.destroy();
        host.destroy();
        return GpuRenderResult.failed(2);
    }

    let t1 = dev_state.begin_plan_ticket(pf.passes^, 1u64) match {
        .ok(t) => { t.ticket_id }
        .err(_) => { zui.destroy(); host.destroy(); return GpuRenderResult.failed(4); }
    };
    if !host.begin_cmd() { zui.destroy(); host.destroy(); return GpuRenderResult.failed(5); }
    let prep1 = zui.prepare_prepared_batches_before_pass(host.cmd_buf, gpu_batches^, dl.masks.as_slice(), t1, true);
    if !prep1.valid { zui.destroy(); host.destroy(); return GpuRenderResult.failed(6); }

    // Deep navy clear background: rgba(15, 23, 42, 255)
    host.begin_render_pass(15.0f32 / 255.0f32, 23.0f32 / 255.0f32, 42.0f32 / 255.0f32, 1.0f32);
    if !zui.record_into_borrowed_render_pass(host.cmd_buf, width, height, prep1^) {
        let _ = zui.cancel_prepared_frame(prep1.lease);
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(7);
    }
    if !dev_state.submit_ticket(t1) {
        let _ = zui.cancel_prepared_frame(prep1.lease);
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(8);
    }
    if !host.end_pass_copy_submit_and_wait(zui~, prep1.lease) {
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(9);
    }
    let _ = dev_state.complete_ticket(t1);
    let f1_t1 = monotonic_now_ns();

    // Frame 2 (Steady-State: reuses cached pipelines & already-uploaded glyph atlas!)
    let f2_t0 = monotonic_now_ns();
    let t2 = dev_state.begin_plan_ticket(pf.passes^, 1u64) match {
        .ok(t) => { t.ticket_id }
        .err(_) => { zui.destroy(); host.destroy(); return GpuRenderResult.failed(10); }
    };
    if !host.begin_cmd() { zui.destroy(); host.destroy(); return GpuRenderResult.failed(11); }
    let prep2 = zui.prepare_prepared_batches_before_pass(host.cmd_buf, gpu_batches^, dl.masks.as_slice(), t2, false);
    if !prep2.valid { zui.destroy(); host.destroy(); return GpuRenderResult.failed(12); }

    host.begin_render_pass(15.0f32 / 255.0f32, 23.0f32 / 255.0f32, 42.0f32 / 255.0f32, 1.0f32);
    if !zui.record_into_borrowed_render_pass(host.cmd_buf, width, height, prep2^) {
        let _ = zui.cancel_prepared_frame(prep2.lease);
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(13);
    }
    if !dev_state.submit_ticket(t2) {
        let _ = zui.cancel_prepared_frame(prep2.lease);
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(14);
    }
    if !host.end_pass_copy_submit_and_wait(zui~, prep2.lease) {
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(15);
    }
    let _ = dev_state.complete_ticket(t2);
    let rgba = host.readback_rgba();
    let f2_t1 = monotonic_now_ns();

    let out = GpuRenderResult {
        ok: true,
        error_stage: 0,
        width: width,
        height: height,
        target_format: host.color_format,
        adapter: clone_adapter_info(host.adapter^),
        rgba_pixels: rgba,
        cold_pipeline_create_us: zui.cold_pipeline_create_us,
        cold_frame_total_us: if f1_t1 >= f1_t0 { (f1_t1 - f1_t0) / 1000u64 } else { 0u64 },
        steady_frame_total_us: if f2_t1 >= f2_t0 { (f2_t1 - f2_t0) / 1000u64 } else { 0u64 },
        pipelines_created: zui.pipelines_created_count,
        pipeline_cache_hits: zui.pipeline_cache_hits,
        batches_recorded: zui.total_batches_recorded,
        instances_drawn: zui.total_instances_drawn,
        prepass_uploads: zui.prepass_uploads_count,
        in_pass_uploads: zui.in_pass_uploads_count,
        degraded_missing_glyphs: prep2.degraded_missing_glyphs,
        zui_devices_created: zui.zui_devices_created,
        zui_queues_submitted: zui.zui_queues_submitted,
        zui_render_passes_ended: zui.zui_render_passes_ended,
        host_queue_submits: host.host_queue_submits,
        submitted_frames: zui.submitted_frames,
        completed_frames: zui.completed_frames,
        reclaimed_slots: zui.reclaimed_slots,
        gfx_completed_tickets: dev_state.total_completed_tickets,
        gfx_active_slots: dev_state.active_slot_count(),
        freetype_active: ft_active,
    };
    zui.destroy();
    host.destroy();
    return out;
}

// Mode 2: Same-Device 3D Host Borrowed-Pass HUD
//   Single VkDevice, single VkRenderPass, single vkQueueSubmit per frame:
//     1. Host pre-pass prepares ZUI atlas & HUD batches BEFORE vkCmdBeginRenderPass
//     2. Host opens render pass & draws 3D background scene (host_3d_scene.spv)
//     3. ZUI borrows the SAME open render pass to overlay translucent clipped HUD + glyphs
//     4. Host rebinds host_3d_scene.spv & draws foreground 3D gold marker AFTER ZUI returns!
//     5. Host ends render pass, submits once, waits fence, reclaims ZUI slot, reads back GPU pixels!
pub fn run_borrowed_pass_3d_hud(shader_dir: [u8]^, width: u32, height: u32) -> GpuRenderResult {
    var host = VulkanHostHarness.create(width, height, shader_dir);
    if !host.ready {
        host.destroy();
        return GpuRenderResult.failed(1);
    }

    var fonts = create_linux_font_registry();
    let ft_active = fonts.has_freetype();
    let hud_dl = build_mode2_hud_draw_list(fonts~);

    let root = zui_abi.RootId.new(2u64, 1u64);
    let surf = zui_abi.SurfaceId.new(2u64, 1u64);
    let dev_id = zui_abi.DeviceId.new(1u64, 1u64);
    var dev_state = zui_gfx.DeviceState.new(dev_id);
    dev_state.attach_surface(surf);

    let vp = zui_abi.RectF.new(0.0, 0.0, f64(width), f64(height));
    let no_uploads: Vec<zui_gfx.PendingAtlasUpload> = Vec.new();
    let opts = zui_gfx.PrepareOptions.borrowed_hud(root, surf, dev_id, vp, 1.0);
    let pf = zui_gfx.prepare_frame(hud_dl^, no_uploads.as_slice(), opts);
    if !zui_gfx.prepared_status_eq(pf.status, zui_gfx.PreparedStatus.Ready) {
        host.destroy();
        return GpuRenderResult.failed(2);
    }

    // Frame 1 (Cold)
    let f1_t0 = monotonic_now_ns();
    var zui = host.create_borrowed_zui_renderer(shader_dir);
    if !zui.initialized {
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(3);
    }

    let hud_batches = zui_gfx.prepare_gpu_batches_from_draw_list(
        hud_dl^,
        f64(width),
        f64(height),
        1.0,
        zui.max_rect_instances_per_slot,
        zui.max_glyph_instances_per_slot
    );
    if !hud_batches.valid {
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(2);
    }

    let t1 = dev_state.begin_plan_ticket(pf.passes^, 1u64) match {
        .ok(t) => { t.ticket_id }
        .err(_) => { zui.destroy(); host.destroy(); return GpuRenderResult.failed(4); }
    };
    if !host.begin_cmd() { zui.destroy(); host.destroy(); return GpuRenderResult.failed(5); }
    let prep1 = zui.prepare_prepared_batches_before_pass(host.cmd_buf, hud_batches^, hud_dl.masks.as_slice(), t1, true);
    if !prep1.valid { zui.destroy(); host.destroy(); return GpuRenderResult.failed(6); }

    // Host opens ONE render pass: clear dark 3D sky rgba(18, 24, 48, 255)
    host.begin_render_pass(18.0f32 / 255.0f32, 24.0f32 / 255.0f32, 48.0f32 / 255.0f32, 1.0f32);
    // 1) Host draws 3D background scene (vertices 0..9: floor quad + emerald hero prism)
    host.draw_host_3d_range(0u32, 9u32);
    // 2) ZUI borrows the SAME open render pass to overlay HUD
    if !zui.record_into_borrowed_render_pass(host.cmd_buf, width, height, prep1^) {
        let _ = zui.cancel_prepared_frame(prep1.lease);
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(7);
    }
    // 3) Host resumes in the SAME render pass and draws foreground 3D gold marker (vertices 9..12)!
    host.draw_host_3d_range(9u32, 3u32);

    if !dev_state.submit_ticket(t1) {
        let _ = zui.cancel_prepared_frame(prep1.lease);
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(8);
    }
    if !host.end_pass_copy_submit_and_wait(zui~, prep1.lease) {
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(9);
    }
    let _ = dev_state.complete_ticket(t1);
    let f1_t1 = monotonic_now_ns();

    // Frame 2 (Steady-State, cached pipelines, 0 atlas re-uploads)
    let f2_t0 = monotonic_now_ns();
    let t2 = dev_state.begin_plan_ticket(pf.passes^, 1u64) match {
        .ok(t) => { t.ticket_id }
        .err(_) => { zui.destroy(); host.destroy(); return GpuRenderResult.failed(10); }
    };
    if !host.begin_cmd() { zui.destroy(); host.destroy(); return GpuRenderResult.failed(11); }
    let prep2 = zui.prepare_prepared_batches_before_pass(host.cmd_buf, hud_batches^, hud_dl.masks.as_slice(), t2, false);
    if !prep2.valid { zui.destroy(); host.destroy(); return GpuRenderResult.failed(12); }

    host.begin_render_pass(18.0f32 / 255.0f32, 24.0f32 / 255.0f32, 48.0f32 / 255.0f32, 1.0f32);
    host.draw_host_3d_range(0u32, 9u32);
    if !zui.record_into_borrowed_render_pass(host.cmd_buf, width, height, prep2^) {
        let _ = zui.cancel_prepared_frame(prep2.lease);
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(13);
    }
    host.draw_host_3d_range(9u32, 3u32);

    if !dev_state.submit_ticket(t2) {
        let _ = zui.cancel_prepared_frame(prep2.lease);
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(14);
    }
    if !host.end_pass_copy_submit_and_wait(zui~, prep2.lease) {
        zui.destroy(); host.destroy(); return GpuRenderResult.failed(15);
    }
    let _ = dev_state.complete_ticket(t2);
    let rgba = host.readback_rgba();
    let f2_t1 = monotonic_now_ns();

    let out = GpuRenderResult {
        ok: true,
        error_stage: 0,
        width: width,
        height: height,
        target_format: host.color_format,
        adapter: clone_adapter_info(host.adapter^),
        rgba_pixels: rgba,
        cold_pipeline_create_us: zui.cold_pipeline_create_us,
        cold_frame_total_us: if f1_t1 >= f1_t0 { (f1_t1 - f1_t0) / 1000u64 } else { 0u64 },
        steady_frame_total_us: if f2_t1 >= f2_t0 { (f2_t1 - f2_t0) / 1000u64 } else { 0u64 },
        pipelines_created: zui.pipelines_created_count,
        pipeline_cache_hits: zui.pipeline_cache_hits,
        batches_recorded: zui.total_batches_recorded,
        instances_drawn: zui.total_instances_drawn,
        prepass_uploads: zui.prepass_uploads_count,
        in_pass_uploads: zui.in_pass_uploads_count,
        degraded_missing_glyphs: prep2.degraded_missing_glyphs,
        zui_devices_created: zui.zui_devices_created,
        zui_queues_submitted: zui.zui_queues_submitted,
        zui_render_passes_ended: zui.zui_render_passes_ended,
        host_queue_submits: host.host_queue_submits,
        submitted_frames: zui.submitted_frames,
        completed_frames: zui.completed_frames,
        reclaimed_slots: zui.reclaimed_slots,
        gfx_completed_tickets: dev_state.total_completed_tickets,
        gfx_active_slots: dev_state.active_slot_count(),
        freetype_active: ft_active,
    };
    zui.destroy();
    host.destroy();
    return out;
}

// ============================================================================
// Part 8: Pixel Verification Helpers & P6 PPM Export
// ============================================================================

pub struct RgbaPixel {
    pub r: u8,
    pub g: u8,
    pub b: u8,
    pub a: u8,
}

pub fn sample_pixel(res: GpuRenderResult^, x: u32, y: u32) -> RgbaPixel {
    if x >= res.width || y >= res.height {
        return RgbaPixel { r: 0u8, g: 0u8, b: 0u8, a: 0u8 };
    }
    let idx = (i64(y) * i64(res.width) + i64(x)) * 4;
    let s = res.rgba_pixels.as_slice();
    if idx + 3 >= s.len() {
        return RgbaPixel { r: 0u8, g: 0u8, b: 0u8, a: 0u8 };
    }
    return RgbaPixel { r: s[idx], g: s[idx + 1], b: s[idx + 2], a: s[idx + 3] };
}

fn count_bright_pixels_in_rect(res: GpuRenderResult^, x0: u32, y0: u32, x1: u32, y1: u32, min_luma: i64) -> i64 {
    var cnt: i64 = 0;
    var y = y0;
    while y < y1 && y < res.height {
        var x = x0;
        while x < x1 && x < res.width {
            let p = sample_pixel(res, x, y);
            let luma = i64(p.r) + i64(p.g) + i64(p.b);
            if luma >= min_luma {
                cnt += 1;
            }
            x += 1u32;
        }
        y += 1u32;
    }
    return cnt;
}

fn abs_diff_u8(a: u8, b: u8) -> i64 {
    let d = i64(a) - i64(b);
    return if d < 0 { -d } else { d };
}

fn pixel_near(p: RgbaPixel, r: u8, g: u8, b: u8, tol: i64) -> bool {
    return abs_diff_u8(p.r, r) <= tol
        && abs_diff_u8(p.g, g) <= tol
        && abs_diff_u8(p.b, b) <= tol;
}

// Verifies ALL Mode 1 GPU pixel & lifecycle invariants on a 480x320 render:
//   0 = PASS; non-zero = specific failing assertion code.
pub fn verify_mode1_batch_result(res: GpuRenderResult^) -> i32 {
    if !res.ok { return 1; }
    if res.zui_devices_created != 0u64 || res.zui_queues_submitted != 0u64 || res.zui_render_passes_ended != 0u64 {
        return 2;
    }
    if res.in_pass_uploads != 0u64 || res.prepass_uploads == 0u64 { return 3; }
    if res.submitted_frames != 2u64 || res.completed_frames != 2u64 || res.reclaimed_slots != 2u64 {
        return 4;
    }
    if res.gfx_completed_tickets != 2u64 || res.gfx_active_slots != 0 { return 5; }
    if res.pipelines_created != 2u64 || res.pipeline_cache_hits < 2u64 { return 6; }
    if res.degraded_missing_glyphs != 1u64 { return 7; }

    // 1. Background untouched at (8, 8): navy (15, 23, 42)
    let bg = sample_pixel(res, 8u32, 8u32);
    if !pixel_near(bg, 15u8, 23u8, 42u8, 3) { return 10; }

    // 2. Scissor clipping proved: rect (16,16,220,160) was clipped to (40,40,140,100).
    //    Point (24, 24) and (192, 90) are INSIDE the rect but OUTSIDE the scissor -> MUST remain navy!
    let clip_out_tl = sample_pixel(res, 24u32, 24u32);
    let clip_out_r = sample_pixel(res, 192u32, 90u32);
    if !pixel_near(clip_out_tl, 15u8, 23u8, 42u8, 3) { return 11; }
    if !pixel_near(clip_out_r, 15u8, 23u8, 42u8, 3) { return 12; }
    //    Point (100, 90) is INSIDE both rect and scissor -> MUST be coral (242, 92, 46)!
    let clip_in = sample_pixel(res, 100u32, 90u32);
    if !pixel_near(clip_in, 242u8, 92u8, 46u8, 8) { return 13; }

    // 3. Premultiplied alpha blending proved:
    //    Teal-only pixel at (235, 60): (0, 166, 184)
    //    Overlap of 50%-alpha rose (240, 61, 122, a=0.5) over teal (0, 166, 184) at (320, 115):
    //    expected = 0.5*(240,61,122) + 0.5*(0,166,184) = (120, 114, 153)!
    let teal_only = sample_pixel(res, 235u32, 60u32);
    if !pixel_near(teal_only, 0u8, 166u8, 184u8, 8) { return 14; }
    let blended = sample_pixel(res, 320u32, 115u32);
    if !pixel_near(blended, 120u8, 114u8, 153u8, 12) { return 15; }

    // 4. Prepared glyph atlas quads visibly rendered on GPU inside caption pill (54..395, 215..265)
    let bright_glyph_px = count_bright_pixels_in_rect(res, 54u32, 215u32, 395u32, 265u32, 420);
    if bright_glyph_px < 120 { return 16; }

    // 5. Degraded missing glyph fallback box visibly rendered at (404..424, 224..252)
    let degraded_px = count_bright_pixels_in_rect(res, 402u32, 222u32, 426u32, 254u32, 280);
    if degraded_px < 15 { return 17; }

    return 0;
}

// Verifies ALL Mode 2 Same-Device 3D Host Borrowed-Pass HUD invariants on a 480x320 render:
//   0 = PASS; non-zero = specific failing assertion code.
pub fn verify_mode2_hud_result(res: GpuRenderResult^) -> i32 {
    if !res.ok { return 1; }
    // ZUI MUST NOT create devices, submit queues, end host render pass, or upload in-pass!
    if res.zui_devices_created != 0u64 || res.zui_queues_submitted != 0u64 || res.zui_render_passes_ended != 0u64 {
        return 2;
    }
    if res.in_pass_uploads != 0u64 || res.prepass_uploads == 0u64 { return 3; }
    if res.host_queue_submits != 2u64 { return 4; } // Exactly 1 host submit per frame (Frame 1 + Frame 2)
    if res.submitted_frames != 2u64 || res.completed_frames != 2u64 || res.reclaimed_slots != 2u64 {
        return 5;
    }
    if res.gfx_completed_tickets != 2u64 || res.gfx_active_slots != 0 { return 6; }
    if res.pipelines_created != 2u64 || res.pipeline_cache_hits < 2u64 { return 7; }

    // 1. 3D scene sky untouched at (460, 12): dark blue (18, 24, 48)
    let sky = sample_pixel(res, 460u32, 12u32);
    if !pixel_near(sky, 18u8, 24u8, 48u8, 4) { return 10; }

    // 2. Background 3D emerald prism NOT cleared by ZUI!
    //    Sample emerald triangle outside HUD at (240, 210): strong green channel (>180), low red (<80)
    let prism = sample_pixel(res, 240u32, 210u32);
    if prism.g < 180u8 || prism.r > 80u8 { return 11; }

    // 3. Translucent HUD panel lets 3D emerald scene shine through!
    //    Sample inside pure translucent HUD glass over the emerald triangle at (240, 98):
    //    must be darker than raw emerald prism (HUD darkened it) yet clearly greener than pure HUD panel!
    let hud_over_3d = sample_pixel(res, 240u32, 98u32);
    if hud_over_3d.g <= 60u8 || hud_over_3d.g >= 180u8 { return 12; }

    // 4. Clipped HUD telemetry bar: inside clip (100, 126) is bright cyan; outside clip (250, 126) is dark track!
    let bar_in = sample_pixel(res, 100u32, 126u32);
    let bar_out = sample_pixel(res, 250u32, 126u32);
    if bar_in.b < 180u8 || bar_in.g < 160u8 { return 13; }
    if bar_out.b > 130u8 || bar_out.g > 130u8 { return 14; }

    // 5. Prepared HUD glyph text ("HUD 3D PASS") visibly rendered inside (46..290, 40..88)
    let hud_glyph_px = count_bright_pixels_in_rect(res, 46u32, 40u32, 290u32, 88u32, 420);
    if hud_glyph_px < 100 { return 15; }

    // 6. Post-HUD foreground 3D gold marker drawn INTACT after ZUI returned!
    //    Triangle vertices in NDC: (0.62, 0.18), (0.92, 0.86), (0.32, 0.86) -> center pixel ~(389, 259)
    let fg_marker = sample_pixel(res, 389u32, 259u32);
    if !pixel_near(fg_marker, 255u8, 214u8, 20u8, 12) { return 16; }

    return 0;
}

fn push_decimal_u64(out: Vec<u8>~, v: u64) {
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

pub fn write_result_ppm(res: GpuRenderResult^, path: [u8]^) -> bool {
    if !res.ok || res.width == 0u32 || res.height == 0u32 { return false; }
    let count = i64(res.width) * i64(res.height);
    let s = res.rgba_pixels.as_slice();
    if s.len() < count * 4 { return false; }

    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(32 + count * 3);
    out.push(80u8); // 'P'
    out.push(54u8); // '6'
    out.push(10u8); // '\n'
    push_decimal_u64(out~, u64(res.width));
    out.push(32u8);
    push_decimal_u64(out~, u64(res.height));
    out.push(10u8);
    out.push(50u8); out.push(53u8); out.push(53u8); out.push(10u8); // "255\n"

    var i: i64 = 0;
    while i < count {
        let at = i * 4;
        out.push(s[at]);
        out.push(s[at + 1]);
        out.push(s[at + 2]);
        i += 1;
    }
    return fs.write_bytes(path, out.as_slice()) match {
        .ok(_) => { true }
        .err(_) => { false }
    };
}
