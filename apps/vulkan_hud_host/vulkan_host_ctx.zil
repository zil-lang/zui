// Host-Owned Vulkan 1.3/1.4 3D Context (`VulkanHostContext`) for `apps/vulkan_hud_host`.
// Simulates a real external 3D game/CAD engine hosting ZUI via the borrowed-device /
// borrowed-render-pass contract:
//   - Host exclusively owns VkInstance, VkPhysicalDevice, VkDevice, VkQueue, VkRenderPass,
//     resizable offscreen VkImage/VkFramebuffer, VkCommandPool/VkCommandBuffer, VkFence,
//     and the host's own `host_3d_scene` SPIR-V 3D graphics pipeline.
//   - ZUI attaches via `create_borrowed_zui_renderer` and creates 0 VkDevices, 0 swapchains,
//     and 0 queues.
//   - Supports live HiDPI viewport resize (`resize_target`) keeping the SAME VkDevice,
//     SAME VkRenderPass, and SAME borrowed `ZuiVulkanRenderer` intact across frames!

import std.fs as fs;
import zui_gfx;
import zui_vulkan_backend as zui_vk;

extern "C" fn dlopen(filename: u8^&, flags: i32) -> c_handle;
extern "C" fn dlsym(handle: c_handle, symbol: u8^&) -> c_handle;
extern "C" fn dlclose(handle: c_handle) -> i32;
extern "C" fn memcpy(dst: c_handle, src: u8^&, n: usize) -> c_handle;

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

fn push_f32_le_vec(out: Vec<u8>~, v: f32) {
    let bits = zui_gfx.f32_to_le_bits(v);
    out.push(u8(bits & 255u32));
    out.push(u8((bits >> 8u32) & 255u32));
    out.push(u8((bits >> 16u32) & 255u32));
    out.push(u8((bits >> 24u32) & 255u32));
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

fn vk_call_create_graphics_pipeline(sym: c_handle, dev: c_handle, info: [u64]^, out_pipe: u64~) -> i32 {
    if sym == c_null() { return -999; }
    var h = sym;
    trust {
        let f = (h.^&.cast.<fn(c_handle, u64, u32, u64^&, c_handle, u64~&) -> i32>()).*;
        return f(dev, 0u64, 1u32, info[0].^&, c_null(), out_pipe.*.~&);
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

struct HostBufferAlloc {
    buf: u64,
    mem: u64,
    mapped: c_handle,
    size: u64,
}

impl HostBufferAlloc {
    fn empty() -> HostBufferAlloc {
        return HostBufferAlloc { buf: 0u64, mem: 0u64, mapped: c_null(), size: 0u64 };
    }
}

fn create_host_visible_buffer(
    dt: zui_vk.VkZuiDeviceTable^,
    dev: c_handle,
    mem_props: zui_vk.VkMemoryPropsRaw^,
    size: u64,
    usage: u32
) -> HostBufferAlloc {
    var bci: [u64; 7] = [0u64; 7];
    w_u32(bci[0..7]~, 0, 12u32);
    w_u64(bci[0..7]~, 24, size);
    w_u32(bci[0..7]~, 32, usage);
    w_u32(bci[0..7]~, 36, 0u32);

    var buf: u64 = 0u64;
    if vk_call_create_obj(dt.p_create_buffer, dev, bci[0..7]^, buf~) != 0 {
        return HostBufferAlloc.empty();
    }
    var reqs: [u64; 3] = [0u64; 3];
    vk_call_get_mem_reqs(dt.p_get_buf_mem_reqs, dev, buf, reqs[0..3]~);
    let alloc_size = r_u64(reqs[0..3]^, 0);
    let type_bits = r_u32(reqs[0..3]^, 16);
    let mem_idx = mem_props.find_memory_type(type_bits, 6u32); // HOST_VISIBLE | HOST_COHERENT
    if mem_idx < 0 {
        vk_call_destroy_obj(dt.p_destroy_buffer, dev, buf);
        return HostBufferAlloc.empty();
    }

    var mai: [u64; 4] = [0u64; 4];
    w_u32(mai[0..4]~, 0, 5u32);
    w_u64(mai[0..4]~, 16, alloc_size);
    w_u32(mai[0..4]~, 24, u32(mem_idx));

    var mem: u64 = 0u64;
    if vk_call_create_obj(dt.p_alloc_memory, dev, mai[0..4]^, mem~) != 0 {
        vk_call_destroy_obj(dt.p_destroy_buffer, dev, buf);
        return HostBufferAlloc.empty();
    }
    if vk_call_bind_mem(dt.p_bind_buf_mem, dev, buf, mem, 0u64) != 0 {
        vk_call_destroy_obj(dt.p_free_memory, dev, mem);
        vk_call_destroy_obj(dt.p_destroy_buffer, dev, buf);
        return HostBufferAlloc.empty();
    }
    var mapped: c_handle = c_null();
    if vk_call_map_memory(dt.p_map_memory, dev, mem, 0u64, alloc_size, mapped~) != 0 {
        vk_call_destroy_obj(dt.p_free_memory, dev, mem);
        vk_call_destroy_obj(dt.p_destroy_buffer, dev, buf);
        return HostBufferAlloc.empty();
    }
    return HostBufferAlloc { buf: buf, mem: mem, mapped: mapped, size: size };
}

fn destroy_buffer_alloc(dt: zui_vk.VkZuiDeviceTable^, dev: c_handle, a: HostBufferAlloc~) {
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

fn create_shader_module_from_file(dt: zui_vk.VkZuiDeviceTable^, dev: c_handle, path: [u8]^) -> u64 {
    let spv = fs.read_to_bytes(path) match {
        .ok(b) => { b }
        .err(_) => { return 0u64; }
    };
    if spv.len() < 20 || (spv.len() % 4) != 0 {
        return 0u64;
    }
    let sl = spv.as_slice();
    if zui_gfx.read_packed_u32_le(sl, 0) != 119734787u32 {
        return 0u64;
    }
    var smci: [u64; 5] = [0u64; 5];
    w_u32(smci[0..5]~, 0, 16u32);
    w_u64(smci[0..5]~, 24, u64(sl.len()));
    w_u64(smci[0..5]~, 32, u8_buf_addr(sl));
    var module: u64 = 0u64;
    if vk_call_create_obj(dt.p_create_shader_module, dev, smci[0..5]^, module~) != 0 {
        return 0u64;
    }
    return module;
}

fn build_host_3d_pipeline(
    dt: zui_vk.VkZuiDeviceTable^,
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

    var pcr: [u64; 2] = [0u64; 2];
    w_u32(pcr[0..2]~, 0, 1u32); // VERTEX stage
    w_u32(pcr[0..2]~, 4, 0u32);
    w_u32(pcr[0..2]~, 8, 64u32); // mat4 mvp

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

    // Per-vertex binding 0: stride = 32B (vec3 pos @ 0 + pad4 + vec4 color @ 16)
    var vbind: [u64; 2] = [0u64; 2];
    w_u32(vbind[0..2]~, 0, 0u32);
    w_u32(vbind[0..2]~, 4, 32u32);
    w_u32(vbind[0..2]~, 8, 0u32);

    var vattrs: [u64; 4] = [0u64; 4];
    w_u32(vattrs[0..4]~, 0, 0u32); w_u32(vattrs[0..4]~, 4, 0u32); w_u32(vattrs[0..4]~, 8, 106u32); w_u32(vattrs[0..4]~, 12, 0u32);
    w_u32(vattrs[0..4]~, 16, 1u32); w_u32(vattrs[0..4]~, 20, 0u32); w_u32(vattrs[0..4]~, 24, 109u32); w_u32(vattrs[0..4]~, 28, 16u32);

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
    w_u32(cba[0..4]~, 0, 0u32);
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
    push_f32_le_vec(out, 0.0f32);
    push_f32_le_vec(out, r);
    push_f32_le_vec(out, g);
    push_f32_le_vec(out, b);
    push_f32_le_vec(out, a);
}

fn wrap_pi(angle: f64) -> f64 {
    let pi = 3.141592653589793;
    let two_pi = 6.283185307179586;
    var a = angle;
    while a > pi { a -= two_pi; }
    while a < -pi { a += two_pi; }
    return a;
}

fn approx_sin(angle: f64) -> f64 {
    let x = wrap_pi(angle);
    let x2 = x * x;
    return x * (1.0 - x2 / 6.0 + (x2 * x2) / 120.0 - (x2 * x2 * x2) / 5040.0);
}

fn approx_cos(angle: f64) -> f64 {
    let x = wrap_pi(angle);
    let x2 = x * x;
    return 1.0 - x2 / 2.0 + (x2 * x2) / 24.0 - (x2 * x2 * x2) / 720.0;
}

pub fn vk_success() -> i32 { return 0; }
pub fn vk_timeout() -> i32 { return 2; }
pub fn vk_error_out_of_host_memory() -> i32 { return -1; }
pub fn vk_error_device_lost() -> i32 { return -4; }

pub enum HostSubmitOutcome {
    Submitted,
    FailedUnsubmitted,
    DeviceLost,
}

pub fn host_submit_outcome_tag(o: HostSubmitOutcome) -> u32 {
    return o match {
        HostSubmitOutcome.Submitted => 1u32,
        HostSubmitOutcome.FailedUnsubmitted => 2u32,
        HostSubmitOutcome.DeviceLost => 3u32,
    };
}

pub fn host_submit_outcome_eq(a: HostSubmitOutcome, b: HostSubmitOutcome) -> bool {
    return host_submit_outcome_tag(a) == host_submit_outcome_tag(b);
}

pub enum HostWaitOutcome {
    NotSubmitted,
    FenceSignaled,
    DeviceIdleConfirmed,
    UnconfirmedWaitFailed,
    DeviceLost,
}

pub fn host_wait_outcome_tag(o: HostWaitOutcome) -> u32 {
    return o match {
        HostWaitOutcome.NotSubmitted => 0u32,
        HostWaitOutcome.FenceSignaled => 1u32,
        HostWaitOutcome.DeviceIdleConfirmed => 2u32,
        HostWaitOutcome.UnconfirmedWaitFailed => 3u32,
        HostWaitOutcome.DeviceLost => 4u32,
    };
}

pub fn host_wait_outcome_eq(a: HostWaitOutcome, b: HostWaitOutcome) -> bool {
    return host_wait_outcome_tag(a) == host_wait_outcome_tag(b);
}

pub struct VulkanHostContext {
    pub ready: bool,
    pub width: u32,
    pub height: u32,
    pub color_format: u32,
    pub adapter: zui_vk.VulkanAdapterInfo,
    pub host_queue_submits: u64,
    pub begin_cmd_calls: u64,
    pub resize_count: u64,
    pub device_lost: bool,
    pub device_idle_failed: bool,
    pub destroy_skipped_in_flight: bool,
    pub destroyed_vulkan_handles: bool,
    pub last_submit_rc: i32,
    pub last_fence_wait_rc: i32,
    pub last_device_idle_rc: i32,
    // Deterministic fault-injection return-code overrides (0 = disabled, real Vulkan calls run untouched)
    pub inject_begin_cmd_rc: i32,
    pub inject_submit_rc: i32,
    pub inject_fence_wait_rc: i32,
    pub inject_device_idle_rc: i32,
    next_renderer_id: u64,

    vk_lib: c_handle,
    p_get_inst_proc: c_handle,
    p_get_dev_proc: c_handle,
    instance: c_handle,
    phys_dev: c_handle,
    device: c_handle,
    queue: c_handle,
    queue_family: u32,
    mem_props: zui_vk.VkMemoryPropsRaw,
    dt: zui_vk.VkZuiDeviceTable,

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

    cmd_pool: u64,
    cmd_buf: c_handle,
    fence: u64,
    color_image: u64,
    color_mem: u64,
    color_view: u64,
    render_pass: u64,
    framebuffer: u64,
    readback_buf: HostBufferAlloc,

    host_3d_layout: u64,
    host_3d_pipeline: u64,
    host_3d_vbuf: HostBufferAlloc,
}

impl VulkanHostContext {
    fn create_target_resources(self~, width: u32, height: u32) -> bool {
        var cici: [u64; 11] = [0u64; 11];
        w_u32(cici[0..11]~, 0, 14u32);
        w_u32(cici[0..11]~, 20, 1u32);
        w_u32(cici[0..11]~, 24, self.color_format);
        w_u32(cici[0..11]~, 28, width);
        w_u32(cici[0..11]~, 32, height);
        w_u32(cici[0..11]~, 36, 1u32);
        w_u32(cici[0..11]~, 40, 1u32);
        w_u32(cici[0..11]~, 44, 1u32);
        w_u32(cici[0..11]~, 48, 1u32);
        w_u32(cici[0..11]~, 52, 0u32);
        w_u32(cici[0..11]~, 56, 17u32); // COLOR_ATTACHMENT | TRANSFER_SRC
        w_u32(cici[0..11]~, 60, 0u32);
        w_u32(cici[0..11]~, 80, 0u32);
        if vk_call_create_obj(self.dt.p_create_image, self.device, cici[0..11]^, self.color_image~) != 0 {
            return false;
        }

        var creqs: [u64; 3] = [0u64; 3];
        vk_call_get_mem_reqs(self.dt.p_get_img_mem_reqs, self.device, self.color_image, creqs[0..3]~);
        let cmem_size = r_u64(creqs[0..3]^, 0);
        let ctype_bits = r_u32(creqs[0..3]^, 16);
        var cmem_idx = self.mem_props.find_memory_type(ctype_bits, 1u32);
        if cmem_idx < 0 { cmem_idx = self.mem_props.find_memory_type(ctype_bits, 0u32); }
        if cmem_idx < 0 { return false; }

        var cmai: [u64; 4] = [0u64; 4];
        w_u32(cmai[0..4]~, 0, 5u32);
        w_u64(cmai[0..4]~, 16, cmem_size);
        w_u32(cmai[0..4]~, 24, u32(cmem_idx));
        if vk_call_create_obj(self.dt.p_alloc_memory, self.device, cmai[0..4]^, self.color_mem~) != 0 {
            return false;
        }
        if vk_call_bind_mem(self.dt.p_bind_img_mem, self.device, self.color_image, self.color_mem, 0u64) != 0 {
            return false;
        }

        var civci: [u64; 10] = [0u64; 10];
        w_u32(civci[0..10]~, 0, 15u32);
        w_u64(civci[0..10]~, 24, self.color_image);
        w_u32(civci[0..10]~, 32, 1u32);
        w_u32(civci[0..10]~, 36, self.color_format);
        w_u32(civci[0..10]~, 56, 1u32);
        w_u32(civci[0..10]~, 64, 1u32);
        w_u32(civci[0..10]~, 72, 1u32);
        if vk_call_create_obj(self.dt.p_create_image_view, self.device, civci[0..10]^, self.color_view~) != 0 {
            return false;
        }

        var cv_arr: [u64; 1] = [self.color_view];
        var fbci: [u64; 8] = [0u64; 8];
        w_u32(fbci[0..8]~, 0, 37u32);
        w_u64(fbci[0..8]~, 24, self.render_pass);
        w_u32(fbci[0..8]~, 32, 1u32);
        w_u64(fbci[0..8]~, 40, u64_buf_addr(cv_arr[0..1]^));
        w_u32(fbci[0..8]~, 48, width);
        w_u32(fbci[0..8]~, 52, height);
        w_u32(fbci[0..8]~, 56, 1u32);
        if vk_call_create_obj(self.p_create_framebuffer, self.device, fbci[0..8]^, self.framebuffer~) != 0 {
            return false;
        }

        let rb_bytes = u64(width) * u64(height) * 4u64;
        self.readback_buf = create_host_visible_buffer(self.dt^, self.device, self.mem_props^, rb_bytes, 2u32);
        if self.readback_buf.buf == 0u64 {
            return false;
        }
        self.width = width;
        self.height = height;
        return true;
    }

    fn destroy_target_resources(self~) {
        if self.device == c_null() { return; }
        destroy_buffer_alloc(self.dt^, self.device, self.readback_buf~);
        vk_call_destroy_obj(self.p_destroy_framebuffer, self.device, self.framebuffer);
        self.framebuffer = 0u64;
        vk_call_destroy_obj(self.dt.p_destroy_image_view, self.device, self.color_view);
        self.color_view = 0u64;
        vk_call_destroy_obj(self.dt.p_destroy_image, self.device, self.color_image);
        self.color_image = 0u64;
        vk_call_destroy_obj(self.dt.p_free_memory, self.device, self.color_mem);
        self.color_mem = 0u64;
    }

    pub fn create(width: u32, height: u32, shader_dir: [u8]^) -> VulkanHostContext {
        let ns_seed = zui_vk.monotonic_now_ns();
        let base_rid = (ns_seed & 281474976710655u64) << 16u64;
        let start_rid = if base_rid != 0u64 { base_rid +% 7u64 } else { 65543u64 };
        var h = VulkanHostContext {
            ready: false,
            width: width,
            height: height,
            color_format: zui_vk.vk_format_r8g8b8a8_unorm(),
            adapter: zui_vk.VulkanAdapterInfo.empty(),
            host_queue_submits: 0u64,
            begin_cmd_calls: 0u64,
            resize_count: 0u64,
            device_lost: false,
            device_idle_failed: false,
            destroy_skipped_in_flight: false,
            destroyed_vulkan_handles: false,
            last_submit_rc: 0,
            last_fence_wait_rc: 0,
            last_device_idle_rc: 0,
            inject_begin_cmd_rc: 0,
            inject_submit_rc: 0,
            inject_fence_wait_rc: 0,
            inject_device_idle_rc: 0,
            next_renderer_id: start_rid,
            vk_lib: c_null(),
            p_get_inst_proc: c_null(),
            p_get_dev_proc: c_null(),
            instance: c_null(),
            phys_dev: c_null(),
            device: c_null(),
            queue: c_null(),
            queue_family: 0u32,
            mem_props: zui_vk.VkMemoryPropsRaw.zero(),
            dt: zui_vk.VkZuiDeviceTable.load(c_null(), c_null()),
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
            readback_buf: HostBufferAlloc.empty(),
            host_3d_layout: 0u64,
            host_3d_pipeline: 0u64,
            host_3d_vbuf: HostBufferAlloc.empty(),
        };

        h.vk_lib = vk_dlopen("libvulkan.so.1");
        if h.vk_lib == c_null() { return h; }
        h.p_get_inst_proc = vk_dlsym(h.vk_lib, "vkGetInstanceProcAddr");
        if h.p_get_inst_proc == c_null() { let _ = h.destroy(); return h; }

        let p_create_instance = call_get_instance_proc_addr(h.p_get_inst_proc, c_null(), "vkCreateInstance");
        if p_create_instance == c_null() { let _ = h.destroy(); return h; }

        let app_name = make_cstr("zui_interactive_3d_host");
        let eng_name = make_cstr("zui_w2_formal_hud");
        var app_info: [u64; 6] = [0u64; 6];
        w_u32(app_info[0..6]~, 0, 0u32);
        w_u64(app_info[0..6]~, 16, u8_buf_addr(app_name.as_slice()));
        w_u32(app_info[0..6]~, 24, 1u32);
        w_u64(app_info[0..6]~, 32, u8_buf_addr(eng_name.as_slice()));
        w_u32(app_info[0..6]~, 40, 1u32);
        w_u32(app_info[0..6]~, 44, zui_vk.vk_make_api_version(1u32, 3u32, 0u32));

        var ici: [u64; 8] = [0u64; 8];
        w_u32(ici[0..8]~, 0, 1u32);
        w_u64(ici[0..8]~, 24, u64_buf_addr(app_info[0..6]^));

        var inst_rc: i32 = -1;
        var p_ci = p_create_instance;
        trust {
            let f = (p_ci.^&.cast.<fn(u64^&, c_handle, c_handle~&) -> i32>()).*;
            inst_rc = f(ici[0..8][0].^&, c_null(), h.instance.~&);
        }
        if inst_rc != 0 || h.instance == c_null() { let _ = h.destroy(); return h; }

        h.p_destroy_instance = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkDestroyInstance");
        h.p_get_dev_proc = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkGetDeviceProcAddr");
        let p_enum_pd = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkEnumeratePhysicalDevices");
        let p_pd_props = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkGetPhysicalDeviceProperties");
        let p_pd_qfp = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkGetPhysicalDeviceQueueFamilyProperties");
        let p_pd_mem = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkGetPhysicalDeviceMemoryProperties");
        let p_create_dev = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkCreateDevice");
        if p_enum_pd == c_null() || p_pd_props == c_null() || p_pd_qfp == c_null() || p_pd_mem == c_null() || p_create_dev == c_null() {
            let _ = h.destroy(); return h;
        }

        var pd_count: u32 = 0u32;
        var p_ep = p_enum_pd;
        trust {
            let f = (p_ep.^&.cast.<fn(c_handle, u32~&, c_handle) -> i32>()).*;
            let _ = f(h.instance, pd_count.~&, c_null());
        }
        if pd_count == 0u32 { let _ = h.destroy(); return h; }
        if pd_count > 16u32 { pd_count = 16u32; }
        var pds: [c_handle; 16] = [c_null(); 16];
        trust {
            let f = (p_ep.^&.cast.<fn(c_handle, u32~&, c_handle~&) -> i32>()).*;
            let _ = f(h.instance, pd_count.~&, pds[0].~&);
        }

        var best_idx: i64 = 0;
        var best_score: i32 = -1;
        var best_props: [u64; 103] = [0u64; 103];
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

        var p_pm = p_pd_mem;
        trust {
            let f = (p_pm.^&.cast.<fn(c_handle, u64~&) -> ()>()).*;
            f(h.phys_dev, h.mem_props.words[0].~&);
        }

        var qf_count: u32 = 0u32;
        var p_pq = p_pd_qfp;
        trust {
            let f = (p_pq.^&.cast.<fn(c_handle, u32~&, c_handle) -> ()>()).*;
            f(h.phys_dev, qf_count.~&, c_null());
        }
        if qf_count == 0u32 { let _ = h.destroy(); return h; }
        if qf_count > 16u32 { qf_count = 16u32; }
        var qfps: [u64; 48] = [0u64; 48];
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
        if !found_qf { let _ = h.destroy(); return h; }

        // Host exclusively creates VkDevice (ZUI creates 0 VkDevices!)
        var prio: [u64; 1] = [0u64; 1];
        w_f32(prio[0..1]~, 0, 1.0f32);
        var dqci: [u64; 5] = [0u64; 5];
        w_u32(dqci[0..5]~, 0, 2u32);
        w_u32(dqci[0..5]~, 20, h.queue_family);
        w_u32(dqci[0..5]~, 24, 1u32);
        w_u64(dqci[0..5]~, 32, u64_buf_addr(prio[0..1]^));

        var dci: [u64; 9] = [0u64; 9];
        w_u32(dci[0..9]~, 0, 3u32);
        w_u32(dci[0..9]~, 20, 1u32);
        w_u64(dci[0..9]~, 24, u64_buf_addr(dqci[0..5]^));

        var dev_rc: i32 = -1;
        var p_cd = p_create_dev;
        trust {
            let f = (p_cd.^&.cast.<fn(c_handle, u64^&, c_handle, c_handle~&) -> i32>()).*;
            dev_rc = f(h.phys_dev, dci[0..9][0].^&, c_null(), h.device.~&);
        }
        if dev_rc != 0 || h.device == c_null() { let _ = h.destroy(); return h; }

        h.dt = zui_vk.VkZuiDeviceTable.load(h.p_get_dev_proc, h.device);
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
            let _ = h.destroy(); return h;
        }

        var p_gq = p_get_queue;
        trust {
            let f = (p_gq.^&.cast.<fn(c_handle, u32, u32, c_handle~&) -> ()>()).*;
            f(h.device, h.queue_family, 0u32, h.queue.~&);
        }

        var cpci: [u64; 3] = [0u64; 3];
        w_u32(cpci[0..3]~, 0, 39u32);
        w_u32(cpci[0..3]~, 16, 2u32);
        w_u32(cpci[0..3]~, 20, h.queue_family);
        if vk_call_create_obj(h.p_create_cmd_pool, h.device, cpci[0..3]^, h.cmd_pool~) != 0 {
            let _ = h.destroy(); return h;
        }

        var cbai: [u64; 4] = [0u64; 4];
        w_u32(cbai[0..4]~, 0, 40u32);
        w_u64(cbai[0..4]~, 16, h.cmd_pool);
        w_u32(cbai[0..4]~, 24, 0u32);
        w_u32(cbai[0..4]~, 28, 1u32);
        var alloc_rc: i32 = -1;
        var p_ac = h.p_alloc_cmd_bufs;
        trust {
            let f = (p_ac.^&.cast.<fn(c_handle, u64^&, c_handle~&) -> i32>()).*;
            alloc_rc = f(h.device, cbai[0..4][0].^&, h.cmd_buf.~&);
        }
        if alloc_rc != 0 || h.cmd_buf == c_null() { let _ = h.destroy(); return h; }

        var fci: [u64; 3] = [0u64; 3];
        w_u32(fci[0..3]~, 0, 8u32);
        if vk_call_create_obj(h.p_create_fence, h.device, fci[0..3]^, h.fence~) != 0 {
            let _ = h.destroy(); return h;
        }

        // Single host-owned VkRenderPass (RGBA8_UNORM, reused across all frames & DPI resizes!)
        var att: [u64; 5] = [0u64; 5];
        w_u32(att[0..5]~, 4, h.color_format);
        w_u32(att[0..5]~, 8, 1u32);
        w_u32(att[0..5]~, 12, 1u32); // LOAD_OP_CLEAR
        w_u32(att[0..5]~, 16, 0u32); // STORE_OP_STORE
        w_u32(att[0..5]~, 20, 2u32);
        w_u32(att[0..5]~, 24, 1u32);
        w_u32(att[0..5]~, 28, 0u32); // UNDEFINED
        w_u32(att[0..5]~, 32, 6u32); // TRANSFER_SRC_OPTIMAL

        var aref: [u64; 1] = [0u64; 1];
        w_u32(aref[0..1]~, 0, 0u32);
        w_u32(aref[0..1]~, 4, 2u32); // COLOR_ATTACHMENT_OPTIMAL

        var subpass: [u64; 9] = [0u64; 9];
        w_u32(subpass[0..9]~, 4, 0u32);
        w_u32(subpass[0..9]~, 24, 1u32);
        w_u64(subpass[0..9]~, 32, u64_buf_addr(aref[0..1]^));

        var dep: [u64; 4] = [0u64; 4];
        w_u32(dep[0..4]~, 0, 0u32);
        w_u32(dep[0..4]~, 4, 4294967295u32);
        w_u32(dep[0..4]~, 8, 1024u32);
        w_u32(dep[0..4]~, 12, 4096u32);
        w_u32(dep[0..4]~, 16, 256u32);
        w_u32(dep[0..4]~, 20, 2048u32);

        var rpci: [u64; 8] = [0u64; 8];
        w_u32(rpci[0..8]~, 0, 38u32);
        w_u32(rpci[0..8]~, 20, 1u32); w_u64(rpci[0..8]~, 24, u64_buf_addr(att[0..5]^));
        w_u32(rpci[0..8]~, 32, 1u32); w_u64(rpci[0..8]~, 40, u64_buf_addr(subpass[0..9]^));
        w_u32(rpci[0..8]~, 48, 1u32); w_u64(rpci[0..8]~, 56, u64_buf_addr(dep[0..4]^));
        if vk_call_create_obj(h.p_create_render_pass, h.device, rpci[0..8]^, h.render_pass~) != 0 {
            let _ = h.destroy(); return h;
        }

        if !h.create_target_resources(width, height) {
            let _ = h.destroy(); return h;
        }

        let resolved_dir = zui_vk.resolve_shader_dir(shader_dir);
        if !build_host_3d_pipeline(
            h.dt^, h.device, h.render_pass, resolved_dir.as_slice(),
            h.host_3d_layout~, h.host_3d_pipeline~
        ) {
            let _ = h.destroy(); return h;
        }
        h.host_3d_vbuf = create_host_visible_buffer(h.dt^, h.device, h.mem_props^, 4096u64, 128u32);
        if h.host_3d_vbuf.buf == 0u64 { let _ = h.destroy(); return h; }

        // Host 3D scene geometry:
        //   0..6:   3D horizon/ground quad (bottom 3D floor visible below & right of HUD)
        //   6..12:  3D camera-rotated emerald prism + coral/violet beacon in right/bottom 3D space
        //   12..15: 3D foreground gold marker drawn AFTER ZUI HUD returns (overlaps HUD bottom-right corner!)
        var verts: Vec<u8> = Vec.new();
        // Ground quad (0..6)
        push_3d_vertex(verts~, -0.96f32, 0.36f32, 0.6f32,  0.09f32, 0.34f32, 0.44f32, 1.0f32);
        push_3d_vertex(verts~,  0.96f32, 0.36f32, 0.6f32,  0.11f32, 0.42f32, 0.48f32, 1.0f32);
        push_3d_vertex(verts~,  0.96f32, 0.94f32, 0.6f32,  0.06f32, 0.22f32, 0.30f32, 1.0f32);
        push_3d_vertex(verts~, -0.96f32, 0.36f32, 0.6f32,  0.09f32, 0.34f32, 0.44f32, 1.0f32);
        push_3d_vertex(verts~,  0.96f32, 0.94f32, 0.6f32,  0.06f32, 0.22f32, 0.30f32, 1.0f32);
        push_3d_vertex(verts~, -0.96f32, 0.94f32, 0.6f32,  0.06f32, 0.22f32, 0.30f32, 1.0f32);

        // Camera-driven 3D emerald/cyan hero prism (6..9, model space around origin)
        push_3d_vertex(verts~,  0.00f32, -0.58f32, 0.3f32,  0.12f32, 0.92f32, 0.48f32, 1.0f32);
        push_3d_vertex(verts~,  0.34f32,  0.46f32, 0.3f32,  0.08f32, 0.78f32, 0.90f32, 1.0f32);
        push_3d_vertex(verts~, -0.34f32,  0.46f32, 0.3f32,  0.20f32, 0.86f32, 0.36f32, 1.0f32);

        // Camera-driven 3D coral/violet secondary wing (9..12, model space around origin)
        push_3d_vertex(verts~, -0.10f32, -0.40f32, 0.25f32, 0.96f32, 0.32f32, 0.52f32, 1.0f32);
        push_3d_vertex(verts~,  0.38f32, -0.05f32, 0.25f32, 0.98f32, 0.66f32, 0.22f32, 1.0f32);
        push_3d_vertex(verts~,  0.08f32,  0.52f32, 0.25f32, 0.56f32, 0.32f32, 0.94f32, 1.0f32);

        // Foreground 3D gold marker (12..15): overlaps bottom-right corner of HUD rect (24..504, 24..364)
        // At 768x480: logical (486, 352) is strictly inside BOTH HUD rect and this gold triangle!
        // At 960x600 (125% HiDPI): physical (607, 440) is strictly inside BOTH HUD rect and this gold triangle!
        push_3d_vertex(verts~,  0.26f32,  0.38f32, 0.1f32,  1.00f32, 0.84f32, 0.08f32, 1.0f32);
        push_3d_vertex(verts~,  0.44f32,  0.64f32, 0.1f32,  1.00f32, 0.84f32, 0.08f32, 1.0f32);
        push_3d_vertex(verts~,  0.14f32,  0.64f32, 0.1f32,  1.00f32, 0.84f32, 0.08f32, 1.0f32);

        copy_bytes_to_mapped(h.host_3d_vbuf.mapped, 0usize, verts.as_slice());
        h.ready = true;
        return h;
    }

    pub fn create_borrowed_zui_renderer(self~, shader_dir: [u8]^) -> zui_vk.ZuiVulkanRenderer {
        let rid = self.next_renderer_id;
        self.next_renderer_id = self.next_renderer_id +% 1u64;
        if self.next_renderer_id == 0u64 {
            self.next_renderer_id = 1u64;
        }
        return zui_vk.ZuiVulkanRenderer.init_borrowed_with_id(
            self.p_get_dev_proc,
            self.device,
            self.mem_props,
            self.render_pass,
            self.color_format,
            shader_dir,
            rid
        );
    }

    // Resizes the offscreen color target & framebuffer while keeping the EXACT SAME
    // VkDevice, VkRenderPass, host 3D pipeline, and borrowed ZuiVulkanRenderer alive!
    pub fn resize_target(self~, new_width: u32, new_height: u32) -> bool {
        if !self.ready || self.device_lost || new_width == 0u32 || new_height == 0u32 {
            return false;
        }
        if self.width == new_width && self.height == new_height {
            return true;
        }
        if self.wait_device_idle_rc() != vk_success() {
            return false;
        }
        self.destroy_target_resources();
        if !self.create_target_resources(new_width, new_height) {
            self.ready = false;
            return false;
        }
        self.resize_count += 1u64;
        return true;
    }

    pub fn cmd_buf_handle(self^) -> c_handle {
        return self.cmd_buf;
    }

    pub fn begin_frame_cmd(self~) -> bool {
        self.begin_cmd_calls += 1u64;
        if !self.ready || self.device_lost { return false; }
        if self.inject_begin_cmd_rc != 0 { return false; }
        var p_rc = self.p_reset_cmd_buf;
        var rc: i32 = -1;
        trust {
            let f = (p_rc.^&.cast.<fn(c_handle, u32) -> i32>()).*;
            rc = f(self.cmd_buf, 0u32);
        }
        if rc != 0 { return false; }

        var cbbi: [u64; 4] = [0u64; 4];
        w_u32(cbbi[0..4]~, 0, 42u32);
        w_u32(cbbi[0..4]~, 16, 1u32);
        var p_bc = self.p_begin_cmd_buf;
        trust {
            let f = (p_bc.^&.cast.<fn(c_handle, u64^&) -> i32>()).*;
            rc = f(self.cmd_buf, cbbi[0..4][0].^&);
        }
        return rc == 0;
    }

    pub fn begin_render_pass(self~, clear_r: f32, clear_g: f32, clear_b: f32, clear_a: f32) {
        var clear_val: [u64; 2] = [0u64; 2];
        w_f32(clear_val[0..2]~, 0, clear_r);
        w_f32(clear_val[0..2]~, 4, clear_g);
        w_f32(clear_val[0..2]~, 8, clear_b);
        w_f32(clear_val[0..2]~, 12, clear_a);

        var rpbi: [u64; 8] = [0u64; 8];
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
            f(self.cmd_buf, rpbi[0..8][0].^&, 0u32);
        }
    }

    fn bind_3d_state_and_draw(self~, mvp: [u64]^, first_vertex: u32, vertex_count: u32) {
        var vp: [u64; 3] = [0u64; 3];
        w_f32(vp[0..3]~, 8, f32(self.width));
        w_f32(vp[0..3]~, 12, f32(self.height));
        w_f32(vp[0..3]~, 20, 1.0f32);
        vk_call_cmd_set_viewport(self.dt.p_cmd_set_viewport, self.cmd_buf, vp[0..3]^);

        var sc: [u64; 2] = [0u64; 2];
        w_u32(sc[0..2]~, 8, self.width);
        w_u32(sc[0..2]~, 12, self.height);
        vk_call_cmd_set_scissor(self.dt.p_cmd_set_scissor, self.cmd_buf, sc[0..2]^);

        vk_call_cmd_bind_pipeline(self.dt.p_cmd_bind_pipeline, self.cmd_buf, 0u32, self.host_3d_pipeline);
        vk_call_cmd_push_constants(self.dt.p_cmd_push_constants, self.cmd_buf, self.host_3d_layout, 1u32, 0u32, 64u32, mvp);
        vk_call_cmd_bind_vertex_buf(self.dt.p_cmd_bind_vertex_bufs, self.cmd_buf, self.host_3d_vbuf.buf, 0u64);
        vk_call_cmd_draw(self.dt.p_cmd_draw, self.cmd_buf, vertex_count, 1u32, first_vertex, 0u32);
    }

    pub fn draw_3d_background(self~, camera_yaw: f64, camera_pitch: f64) {
        let cy = approx_cos(camera_yaw);
        let sy = approx_sin(camera_yaw);
        let sp = approx_sin(camera_pitch);

        // 1. Ground horizon shifted gently by pitch
        var mvp_ground: [u64; 8] = [0u64; 8];
        w_f32(mvp_ground[0..8]~, 0, 1.0f32);
        w_f32(mvp_ground[0..8]~, 20, 1.0f32);
        w_f32(mvp_ground[0..8]~, 40, 1.0f32);
        w_f32(mvp_ground[0..8]~, 52, f32(-sp * 0.14)); // col3.y translation
        w_f32(mvp_ground[0..8]~, 60, 1.0f32);
        self.bind_3d_state_and_draw(mvp_ground[0..8]^, 0u32, 6u32);

        // 2. Camera-rotated 3D hero prism & coral/violet wing in right/bottom 3D space (column-major mat4)
        let tx = 0.60 + sy * 0.12;
        let ty = 0.04 - sp * 0.22;
        var mvp_hero: [u64; 8] = [0u64; 8];
        // col 0: (cy, sy, 0, 0)
        w_f32(mvp_hero[0..8]~, 0, f32(cy));
        w_f32(mvp_hero[0..8]~, 4, f32(sy));
        // col 1: (-sy, cy, 0, 0)
        w_f32(mvp_hero[0..8]~, 16, f32(-sy));
        w_f32(mvp_hero[0..8]~, 20, f32(cy));
        // col 2: (0, 0, 1, 0)
        w_f32(mvp_hero[0..8]~, 40, 1.0f32);
        // col 3: (tx, ty, 0, 1)
        w_f32(mvp_hero[0..8]~, 48, f32(tx));
        w_f32(mvp_hero[0..8]~, 52, f32(ty));
        w_f32(mvp_hero[0..8]~, 60, 1.0f32);
        self.bind_3d_state_and_draw(mvp_hero[0..8]^, 6u32, 6u32);
    }

    pub fn draw_3d_foreground_marker(self~) {
        var mvp_id: [u64; 8] = [0u64; 8];
        w_f32(mvp_id[0..8]~, 0, 1.0f32);
        w_f32(mvp_id[0..8]~, 20, 1.0f32);
        w_f32(mvp_id[0..8]~, 40, 1.0f32);
        w_f32(mvp_id[0..8]~, 60, 1.0f32);
        self.bind_3d_state_and_draw(mvp_id[0..8]^, 12u32, 3u32);
    }

    pub fn end_pass_copy_and_submit(self~) -> HostSubmitOutcome {
        var p_erp = self.p_cmd_end_render_pass;
        trust {
            let f = (p_erp.^&.cast.<fn(c_handle) -> ()>()).*;
            f(self.cmd_buf);
        }

        var region: [u64; 7] = [0u64; 7];
        w_u64(region[0..7]~, 0, 0u64);
        w_u32(region[0..7]~, 16, 1u32);
        w_u32(region[0..7]~, 28, 1u32);
        w_u32(region[0..7]~, 44, self.width);
        w_u32(region[0..7]~, 48, self.height);
        w_u32(region[0..7]~, 52, 1u32);
        vk_call_cmd_copy_img_to_buf(
            self.p_cmd_copy_img_to_buf,
            self.cmd_buf,
            self.color_image,
            6u32,
            self.readback_buf.buf,
            region[0..7]^
        );

        var p_ec = self.p_end_cmd_buf;
        var rc: i32 = -1;
        trust {
            let f = (p_ec.^&.cast.<fn(c_handle) -> i32>()).*;
            rc = f(self.cmd_buf);
        }
        if rc != vk_success() {
            self.last_submit_rc = rc;
            if rc == vk_error_device_lost() {
                self.device_lost = true;
                return HostSubmitOutcome.DeviceLost;
            }
            return HostSubmitOutcome.FailedUnsubmitted;
        }

        var fen: u64 = self.fence;
        var p_rf = self.p_reset_fences;
        trust {
            let f = (p_rf.^&.cast.<fn(c_handle, u32, u64^&) -> i32>()).*;
            rc = f(self.device, 1u32, fen.^&);
        }
        if rc != vk_success() {
            self.last_submit_rc = rc;
            if rc == vk_error_device_lost() {
                self.device_lost = true;
                return HostSubmitOutcome.DeviceLost;
            }
            return HostSubmitOutcome.FailedUnsubmitted;
        }

        if self.inject_submit_rc != 0 {
            rc = self.inject_submit_rc;
        } else {
            var cb_arr: [u64; 1] = [c_handle_to_u64(self.cmd_buf)];
            var si: [u64; 9] = [0u64; 9];
            w_u32(si[0..9]~, 0, 4u32);
            w_u32(si[0..9]~, 40, 1u32);
            w_u64(si[0..9]~, 48, u64_buf_addr(cb_arr[0..1]^));

            var p_qs = self.p_queue_submit;
            trust {
                let f = (p_qs.^&.cast.<fn(c_handle, u32, u64^&, u64) -> i32>()).*;
                rc = f(self.queue, 1u32, si[0..9][0].^&, self.fence);
            }
        }
        self.last_submit_rc = rc;
        if rc == vk_error_device_lost() {
            self.device_lost = true;
            return HostSubmitOutcome.DeviceLost;
        }
        if rc != vk_success() {
            return HostSubmitOutcome.FailedUnsubmitted;
        }
        self.host_queue_submits += 1u64;
        return HostSubmitOutcome.Submitted;
    }

    // Waits on the submitted frame's host fence and strictly classifies the completion outcome:
    //   - vkWaitForFences == VK_SUCCESS (0) -> FenceSignaled
    //   - vkWaitForFences == VK_ERROR_DEVICE_LOST (-4) -> DeviceLost (no idle fallback)
    //   - Otherwise (e.g. VK_TIMEOUT): falls back to vkDeviceWaitIdle and inspects its exact rc:
    //       * VK_SUCCESS (0) -> DeviceIdleConfirmed
    //       * VK_ERROR_DEVICE_LOST (-4) -> DeviceLost
    //       * Any other failure -> UnconfirmedWaitFailed (GPU completion NOT proven!)
    pub fn wait_submitted_frame(self~) -> HostWaitOutcome {
        var fen: u64 = self.fence;
        var rc: i32 = -1;
        if self.inject_fence_wait_rc != 0 {
            rc = self.inject_fence_wait_rc;
        } else {
            var p_wf = self.p_wait_for_fences;
            trust {
                let f = (p_wf.^&.cast.<fn(c_handle, u32, u64^&, u32, u64) -> i32>()).*;
                rc = f(self.device, 1u32, fen.^&, 1u32, 10000000000u64);
            }
        }
        self.last_fence_wait_rc = rc;
        if rc == vk_success() {
            return HostWaitOutcome.FenceSignaled;
        }
        if rc == vk_error_device_lost() {
            self.device_lost = true;
            return HostWaitOutcome.DeviceLost;
        }

        let idle_rc = self.wait_device_idle_rc();
        if idle_rc == vk_success() {
            return HostWaitOutcome.DeviceIdleConfirmed;
        }
        if idle_rc == vk_error_device_lost() {
            self.device_lost = true;
            return HostWaitOutcome.DeviceLost;
        }
        return HostWaitOutcome.UnconfirmedWaitFailed;
    }

    pub fn end_pass_copy_submit_and_wait(self~, zui: zui_vk.ZuiVulkanRenderer~, lease: zui_vk.GpuFrameLease) -> HostWaitOutcome {
        let sub = self.end_pass_copy_and_submit();
        let sub_ok = sub match {
            HostSubmitOutcome.Submitted => true,
            HostSubmitOutcome.DeviceLost => {
                let _ = zui.on_submit_failed(lease);
                zui.mark_device_wait_failed();
                return HostWaitOutcome.DeviceLost;
            }
            HostSubmitOutcome.FailedUnsubmitted => {
                let _ = zui.on_submit_failed(lease);
                return HostWaitOutcome.NotSubmitted;
            }
        };
        if !sub_ok {
            let _ = zui.on_submit_failed(lease);
            return HostWaitOutcome.NotSubmitted;
        }

        let marked = zui.mark_frame_submitted(lease);
        let wait_res = self.wait_submitted_frame();
        return wait_res match {
            HostWaitOutcome.FenceSignaled => {
                if marked {
                    let _ = zui.on_host_fence_completed(lease);
                } else {
                    let _ = zui.cancel_prepared_frame(lease);
                }
                HostWaitOutcome.FenceSignaled
            }
            HostWaitOutcome.DeviceIdleConfirmed => {
                if marked {
                    let _ = zui.on_host_fence_completed(lease);
                } else {
                    let _ = zui.cancel_prepared_frame(lease);
                }
                HostWaitOutcome.DeviceIdleConfirmed
            }
            HostWaitOutcome.DeviceLost => {
                zui.mark_device_wait_failed();
                HostWaitOutcome.DeviceLost
            }
            HostWaitOutcome.UnconfirmedWaitFailed => {
                zui.mark_device_wait_failed();
                HostWaitOutcome.UnconfirmedWaitFailed
            }
            HostWaitOutcome.NotSubmitted => {
                zui.mark_device_wait_failed();
                HostWaitOutcome.UnconfirmedWaitFailed
            }
        };
    }

    pub fn readback_rgba(self^) -> Vec<u8> {
        let total = i64(self.width) * i64(self.height) * 4;
        return copy_mapped_to_vec(self.readback_buf.mapped, total);
    }

    fn raw_device_wait_idle_rc(self~) -> i32 {
        if self.device == c_null() || self.p_device_wait_idle == c_null() {
            return -1;
        }
        var p_wi = self.p_device_wait_idle;
        var rc: i32 = -1;
        trust {
            let f = (p_wi.^&.cast.<fn(c_handle) -> i32>()).*;
            rc = f(self.device);
        }
        return rc;
    }

    pub fn wait_device_idle_rc(self~) -> i32 {
        let rc = if self.inject_device_idle_rc != 0 {
            self.inject_device_idle_rc
        } else {
            self.raw_device_wait_idle_rc()
        };
        self.last_device_idle_rc = rc;
        if rc == vk_success() {
            self.device_idle_failed = false;
        } else if rc == vk_error_device_lost() {
            self.device_lost = true;
            self.device_idle_failed = true;
        } else {
            self.device_idle_failed = true;
        }
        return rc;
    }

    pub fn wait_device_idle(self~) -> bool {
        return self.wait_device_idle_rc() == vk_success();
    }

    // Best-effort raw vkDeviceWaitIdle before device-lost teardown so simulated-fault
    // submissions on real Vulkan drivers quiesce before ZUI/host handles are destroyed;
    // on a genuinely lost device Vulkan returns VK_ERROR_DEVICE_LOST immediately and
    // teardown still proceeds cleanly.
    pub fn drain_device_for_device_lost_teardown(self~) {
        if self.device != c_null() {
            let _ = self.raw_device_wait_idle_rc();
        }
    }

    // Destroys host Vulkan objects ONLY when device idle is confirmed (`VK_SUCCESS`) or
    // device loss (`VK_ERROR_DEVICE_LOST`) was explicitly observed. If idle wait fails
    // with any non-device-lost error, refuses to destroy potentially in-use GPU handles!
    pub fn destroy(self~) -> bool {
        if self.destroyed_vulkan_handles {
            self.ready = false;
            return true;
        }
        if self.device != c_null() {
            if self.device_lost {
                // Per Vulkan spec, object destruction is permitted after VK_ERROR_DEVICE_LOST.
                // Best-effort raw idle wait ensures software Vulkan drains any simulated-fault submission.
                let _ = self.raw_device_wait_idle_rc();
            } else {
                let idle_rc = self.wait_device_idle_rc();
                if idle_rc == vk_error_device_lost() {
                    let _ = self.raw_device_wait_idle_rc();
                } else if idle_rc != vk_success() {
                    self.destroy_skipped_in_flight = true;
                    self.ready = false;
                    return false;
                }
            }
            destroy_buffer_alloc(self.dt^, self.device, self.host_3d_vbuf~);
            self.destroy_target_resources();
            vk_call_destroy_obj(self.dt.p_destroy_pipeline, self.device, self.host_3d_pipeline);
            self.host_3d_pipeline = 0u64;
            vk_call_destroy_obj(self.dt.p_destroy_pipeline_layout, self.device, self.host_3d_layout);
            self.host_3d_layout = 0u64;
            vk_call_destroy_obj(self.p_destroy_render_pass, self.device, self.render_pass);
            self.render_pass = 0u64;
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
        self.destroyed_vulkan_handles = true;
        return true;
    }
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

pub fn write_rgba_ppm(rgba: [u8]^, width: u32, height: u32, path: [u8]^) -> bool {
    if width == 0u32 || height == 0u32 { return false; }
    let count = i64(width) * i64(height);
    if rgba.len() < count * 4 { return false; }

    var out: Vec<u8> = Vec.new();
    let _ = out.reserve(32 + count * 3);
    out.push(80u8);
    out.push(54u8);
    out.push(10u8);
    push_decimal_u64(out~, u64(width));
    out.push(32u8);
    push_decimal_u64(out~, u64(height));
    out.push(10u8);
    out.push(50u8); out.push(53u8); out.push(53u8); out.push(10u8);

    var i: i64 = 0;
    while i < count {
        let at = i * 4;
        out.push(rgba[at]);
        out.push(rgba[at + 1]);
        out.push(rgba[at + 2]);
        i += 1;
    }
    return fs.write_bytes(path, out.as_slice()) match {
        .ok(_) => { true }
        .err(_) => { false }
    };
}
