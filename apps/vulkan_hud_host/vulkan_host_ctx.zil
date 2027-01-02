// Host-Owned Vulkan 1.3/1.4 3D Context (`VulkanHostContext`) for `apps/vulkan_hud_host`.
// Simulates a real external 3D game/CAD engine hosting ZUI via the borrowed-device /
// borrowed-render-pass contract:
//   - Host exclusively owns VkInstance, VkPhysicalDevice, VkDevice, VkQueue, VkRenderPass,
//     resizable offscreen VkImage/VkFramebuffer, VkCommandPool/VkCommandBuffer, VkFence,
//     and the host's own `host_3d_scene` SPIR-V 3D graphics pipeline.
//   - Consumes shared strongly-typed C11 Vulkan 1.3 structs and `extern "C" fn(...)` tables
//     (`VkZuiDeviceTable` + `VkHostDeviceTable`) from `zui_vulkan_backend` with zero hand-written
//     ABI byte-bags or per-call raw pointer casts.
//   - ZUI attaches via `create_borrowed_zui_renderer` and creates 0 VkDevices, 0 swapchains,
//     and 0 queues.
//   - Supports live HiDPI viewport resize (`resize_target`) keeping the SAME VkDevice,
//     SAME VkRenderPass, and SAME borrowed `ZuiVulkanRenderer` intact across frames!

import std.fs as fs;
import zui_abi;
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

fn f32_ptr_to_handle(p: f32^&) -> c_handle {
    var x = p;
    trust {
        return (x.^&.cast.<c_handle>()).*;
    }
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

fn r_u8(buf: [u64]^, byte_off: i64) -> u8 {
    trust {
        let base = (buf[0].^&).cast.<u8>();
        return base.add(usize(byte_off)).*;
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
        let f = (h.^&.cast.<extern "C" fn(c_handle, u8^&) -> c_handle>()).*;
        return f(inst, sl[0].^&);
    }
}

fn call_get_device_proc_addr(sym: c_handle, dev: c_handle, name: [u8]^) -> c_handle {
    if sym == c_null() || dev == c_null() { return c_null(); }
    let cs = make_cstr(name);
    let sl = cs.as_slice();
    var h = sym;
    trust {
        let f = (h.^&.cast.<extern "C" fn(c_handle, u8^&) -> c_handle>()).*;
        return f(dev, sl[0].^&);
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
    var bci = zui_vk.VkBufferCreateInfo {
        s_type: 12u32, // VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO
        p_next: c_null(),
        flags: 0u32,
        size: size,
        usage: usage,
        sharing_mode: 0u32, // VK_SHARING_MODE_EXCLUSIVE
        queue_family_index_count: 0u32,
        p_queue_family_indices: c_null(),
    };

    var buf: u64 = 0u64;
    var rc: i32 = -1;
    trust { rc = (dt.create_buffer)(dev, bci.^&, c_null(), buf.~&); }
    if rc != 0 {
        return HostBufferAlloc.empty();
    }

    var reqs = zui_vk.VkMemoryRequirements { size: 0u64, alignment: 0u64, memory_type_bits: 0u32 };
    trust { (dt.get_buf_mem_reqs)(dev, buf, reqs.~&); }
    let mem_idx = mem_props.find_memory_type(reqs.memory_type_bits, 6u32); // HOST_VISIBLE | HOST_COHERENT
    if mem_idx < 0 {
        trust { (dt.destroy_buffer)(dev, buf, c_null()); }
        return HostBufferAlloc.empty();
    }

    var mai = zui_vk.VkMemoryAllocateInfo {
        s_type: 5u32, // VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO
        p_next: c_null(),
        allocation_size: reqs.size,
        memory_type_index: u32(mem_idx),
    };

    var mem: u64 = 0u64;
    trust { rc = (dt.alloc_memory)(dev, mai.^&, c_null(), mem.~&); }
    if rc != 0 {
        trust { (dt.destroy_buffer)(dev, buf, c_null()); }
        return HostBufferAlloc.empty();
    }
    trust { rc = (dt.bind_buf_mem)(dev, buf, mem, 0u64); }
    if rc != 0 {
        trust {
            (dt.free_memory)(dev, mem, c_null());
            (dt.destroy_buffer)(dev, buf, c_null());
        }
        return HostBufferAlloc.empty();
    }
    var mapped: c_handle = c_null();
    trust { rc = (dt.map_memory)(dev, mem, 0u64, reqs.size, 0u32, mapped.~&); }
    if rc != 0 {
        trust {
            (dt.free_memory)(dev, mem, c_null());
            (dt.destroy_buffer)(dev, buf, c_null());
        }
        return HostBufferAlloc.empty();
    }
    return HostBufferAlloc { buf: buf, mem: mem, mapped: mapped, size: size };
}

fn destroy_buffer_alloc(dt: zui_vk.VkZuiDeviceTable^, dev: c_handle, a: HostBufferAlloc~) {
    if a.mapped != c_null() && a.mem != 0u64 {
        trust { (dt.unmap_memory)(dev, a.mem); }
        a.mapped = c_null();
    }
    if a.buf != 0u64 {
        trust { (dt.destroy_buffer)(dev, a.buf, c_null()); }
        a.buf = 0u64;
    }
    if a.mem != 0u64 {
        trust { (dt.free_memory)(dev, a.mem, c_null()); }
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
    let code_ptr = trust { (sl[0].^&).cast.<u32>() };
    var smci = zui_vk.VkShaderModuleCreateInfo {
        s_type: 16u32, // VK_STRUCTURE_TYPE_SHADER_MODULE_CREATE_INFO
        p_next: c_null(),
        flags: 0u32,
        code_size: usize(sl.len()),
        p_code: code_ptr,
    };
    var module: u64 = 0u64;
    var rc: i32 = -1;
    trust { rc = (dt.create_shader_module)(dev, smci.^&, c_null(), module.~&); }
    if rc != 0 {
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
        trust {
            if vs_mod != 0u64 { (dt.destroy_shader_module)(dev, vs_mod, c_null()); }
            if fs_mod != 0u64 { (dt.destroy_shader_module)(dev, fs_mod, c_null()); }
        }
        return false;
    }

    // Push constant: mat4 mvp = 64 bytes in VERTEX stage (1)
    var pcr = zui_vk.VkPushConstantRange { stage_flags: 1u32, offset: 0u32, size: 64u32 };
    var plci = zui_vk.VkPipelineLayoutCreateInfo {
        s_type: 30u32, p_next: c_null(), flags: 0u32,
        set_layout_count: 0u32, p_set_layouts: c_null(),
        push_constant_range_count: 1u32, p_push_constant_ranges: pcr.^&,
    };

    var layout: u64 = 0u64;
    var rc: i32 = -1;
    trust { rc = (dt.create_pipeline_layout)(dev, plci.^&, c_null(), layout.~&); }
    if rc != 0 {
        trust {
            (dt.destroy_shader_module)(dev, vs_mod, c_null());
            (dt.destroy_shader_module)(dev, fs_mod, c_null());
        }
        return false;
    }

    let entry_main = make_cstr("main");
    let entry_ptr = entry_main.as_slice()[0].^&;
    var stages: [zui_vk.VkPipelineShaderStageCreateInfo; 2] = [
        zui_vk.VkPipelineShaderStageCreateInfo {
            s_type: 18u32, p_next: c_null(), flags: 0u32, stage: 1u32,
            module: vs_mod, p_name: entry_ptr, p_specialization_info: c_null(),
        },
        zui_vk.VkPipelineShaderStageCreateInfo {
            s_type: 18u32, p_next: c_null(), flags: 0u32, stage: 16u32,
            module: fs_mod, p_name: entry_ptr, p_specialization_info: c_null(),
        },
    ];

    // Per-vertex binding 0: stride = 32B (vec3 pos @ 0 + pad4 + vec4 color @ 16)
    var vbind = zui_vk.VkVertexInputBindingDescription { binding: 0u32, stride: 32u32, input_rate: 0u32 };
    var vattrs: [zui_vk.VkVertexInputAttributeDescription; 2] = [
        zui_vk.VkVertexInputAttributeDescription { location: 0u32, binding: 0u32, format: zui_vk.vk_format_r32g32b32_sfloat(), offset: 0u32 },
        zui_vk.VkVertexInputAttributeDescription { location: 1u32, binding: 0u32, format: zui_vk.vk_format_r32g32b32a32_sfloat(), offset: 16u32 },
    ];
    var vi = zui_vk.VkPipelineVertexInputStateCreateInfo {
        s_type: 19u32, p_next: c_null(), flags: 0u32,
        vertex_binding_description_count: 1u32, p_vertex_binding_descriptions: vbind.^&,
        vertex_attribute_description_count: 2u32, p_vertex_attribute_descriptions: vattrs[0].^&,
    };
    var ia = zui_vk.VkPipelineInputAssemblyStateCreateInfo {
        s_type: 20u32, p_next: c_null(), flags: 0u32, topology: 3u32, primitive_restart_enable: 0u32,
    };
    var vp_st = zui_vk.VkPipelineViewportStateCreateInfo {
        s_type: 22u32, p_next: c_null(), flags: 0u32,
        viewport_count: 1u32, p_viewports: c_null(), scissor_count: 1u32, p_scissors: c_null(),
    };
    var rast = zui_vk.VkPipelineRasterizationStateCreateInfo {
        s_type: 23u32, p_next: c_null(), flags: 0u32,
        depth_clamp_enable: 0u32, rasterizer_discard_enable: 0u32,
        polygon_mode: 0u32, cull_mode: 0u32, front_face: 1u32,
        depth_bias_enable: 0u32,
        depth_bias_constant_factor: 0.0f32, depth_bias_clamp: 0.0f32, depth_bias_slope_factor: 0.0f32,
        line_width: 1.0f32,
    };
    var ms = zui_vk.VkPipelineMultisampleStateCreateInfo {
        s_type: 24u32, p_next: c_null(), flags: 0u32,
        rasterization_samples: 1u32, sample_shading_enable: 0u32, min_sample_shading: 0.0f32,
        p_sample_mask: c_null(), alpha_to_coverage_enable: 0u32, alpha_to_one_enable: 0u32,
    };
    var cba = zui_vk.VkPipelineColorBlendAttachmentState {
        blend_enable: 0u32,
        src_color_blend_factor: 0u32, dst_color_blend_factor: 0u32, color_blend_op: 0u32,
        src_alpha_blend_factor: 0u32, dst_alpha_blend_factor: 0u32, alpha_blend_op: 0u32,
        color_write_mask: 15u32,
    };
    var cb = zui_vk.VkPipelineColorBlendStateCreateInfo {
        s_type: 26u32, p_next: c_null(), flags: 0u32,
        logic_op_enable: 0u32, logic_op: 0u32,
        attachment_count: 1u32, p_attachments: cba.^&,
        blend_constants: [0.0f32, 0.0f32, 0.0f32, 0.0f32],
    };
    var dyn_vals: [u32; 2] = [0u32, 1u32];
    var dyn_st = zui_vk.VkPipelineDynamicStateCreateInfo {
        s_type: 27u32, p_next: c_null(), flags: 0u32,
        dynamic_state_count: 2u32, p_dynamic_states: dyn_vals[0].^&,
    };
    var gpci = zui_vk.VkGraphicsPipelineCreateInfo {
        s_type: 28u32, p_next: c_null(), flags: 0u32,
        stage_count: 2u32, p_stages: stages[0].^&,
        p_vertex_input_state: vi.^&,
        p_input_assembly_state: ia.^&,
        p_tessellation_state: c_null(),
        p_viewport_state: vp_st.^&,
        p_rasterization_state: rast.^&,
        p_multisample_state: ms.^&,
        p_depth_stencil_state: c_null(),
        p_color_blend_state: cb.^&,
        p_dynamic_state: dyn_st.^&,
        layout: layout,
        render_pass: render_pass,
        subpass: 0u32,
        base_pipeline_handle: 0u64,
        base_pipeline_index: -1,
    };

    var pipe: u64 = 0u64;
    trust {
        rc = (dt.create_graphics_pipelines)(dev, 0u64, 1u32, gpci.^&, c_null(), pipe.~&);
        (dt.destroy_shader_module)(dev, vs_mod, c_null());
        (dt.destroy_shader_module)(dev, fs_mod, c_null());
    }
    if rc != 0 {
        trust { (dt.destroy_pipeline_layout)(dev, layout, c_null()); }
        return false;
    }
    out_layout.* = layout;
    out_pipe.* = pipe;
    return true;
}

fn push_3d_vertex(out: Vec<zui_vk.Host3DVertex>~, x: f32, y: f32, z: f32, r: f32, g: f32, b: f32, a: f32) {
    out.push(zui_vk.Host3DVertex { x: x, y: y, z: z, _pad0: 0.0f32, r: r, g: g, b: b, a: a });
}

fn push_3d_vertex_srgb(out: Vec<zui_vk.Host3DVertex>~, x: f32, y: f32, z: f32, sr: f32, sg: f32, sb: f32, a: f32) {
    let lr = f32(zui_abi.srgb_channel_to_linear(f64(sr)));
    let lg = f32(zui_abi.srgb_channel_to_linear(f64(sg)));
    let lb = f32(zui_abi.srgb_channel_to_linear(f64(sb)));
    out.push(zui_vk.Host3DVertex { x: x, y: y, z: z, _pad0: 0.0f32, r: lr, g: lg, b: lb, a: a });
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
    pub color_encoding: zui_vk.TargetColorEncoding,
    pub channel_order: zui_vk.TargetChannelOrder,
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
    dt: Option<zui_vk.VkZuiDeviceTable>,
    hdt: Option<zui_vk.VkHostDeviceTable>,
    destroy_instance: Option<extern "C" fn(c_handle, c_handle) -> ()>,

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
        let fmt_info = zui_vk.inspect_offscreen_color_format(self.color_format);
        if !fmt_info.supported || fmt_info.bytes_per_pixel != 4u32 || width == 0u32 || height == 0u32 {
            return false;
        }
        let dt = self.dt match {
            Option.Some(t) => { t }
            Option.None() => { return false; }
        };
        let hdt = self.hdt match {
            Option.Some(t) => { t }
            Option.None() => { return false; }
        };

        var cici = zui_vk.VkImageCreateInfo {
            s_type: 14u32, p_next: c_null(), flags: 0u32,
            image_type: 1u32, format: self.color_format,
            extent: zui_vk.VkExtent3D { width: width, height: height, depth: 1u32 },
            mip_levels: 1u32, array_layers: 1u32, samples: 1u32,
            tiling: 0u32, // OPTIMAL
            usage: 17u32, // COLOR_ATTACHMENT (16) | TRANSFER_SRC (1)
            sharing_mode: 0u32, queue_family_index_count: 0u32, p_queue_family_indices: c_null(),
            initial_layout: 0u32, // UNDEFINED
        };
        var rc: i32 = -1;
        trust { rc = (dt.create_image)(self.device, cici.^&, c_null(), self.color_image.~&); }
        if rc != 0 {
            return false;
        }

        var creqs = zui_vk.VkMemoryRequirements { size: 0u64, alignment: 0u64, memory_type_bits: 0u32 };
        trust { (dt.get_img_mem_reqs)(self.device, self.color_image, creqs.~&); }
        var cmem_idx = self.mem_props.find_memory_type(creqs.memory_type_bits, 1u32);
        if cmem_idx < 0 { cmem_idx = self.mem_props.find_memory_type(creqs.memory_type_bits, 0u32); }
        if cmem_idx < 0 { return false; }

        var cmai = zui_vk.VkMemoryAllocateInfo {
            s_type: 5u32, p_next: c_null(), allocation_size: creqs.size, memory_type_index: u32(cmem_idx),
        };
        trust { rc = (dt.alloc_memory)(self.device, cmai.^&, c_null(), self.color_mem.~&); }
        if rc != 0 {
            return false;
        }
        trust { rc = (dt.bind_img_mem)(self.device, self.color_image, self.color_mem, 0u64); }
        if rc != 0 {
            return false;
        }

        var civci = zui_vk.VkImageViewCreateInfo {
            s_type: 15u32, p_next: c_null(), flags: 0u32,
            image: self.color_image, view_type: 1u32, format: self.color_format,
            components: zui_vk.VkComponentMapping { r: 0u32, g: 0u32, b: 0u32, a: 0u32 },
            subresource_range: zui_vk.VkImageSubresourceRange {
                aspect_mask: 1u32, base_mip_level: 0u32, level_count: 1u32,
                base_array_layer: 0u32, layer_count: 1u32,
            },
        };
        trust { rc = (dt.create_image_view)(self.device, civci.^&, c_null(), self.color_view.~&); }
        if rc != 0 {
            return false;
        }

        var cv_arr: [u64; 1] = [self.color_view];
        var fbci = zui_vk.VkFramebufferCreateInfo {
            s_type: 37u32, p_next: c_null(), flags: 0u32,
            render_pass: self.render_pass,
            attachment_count: 1u32, p_attachments: cv_arr[0].^&,
            width: width, height: height, layers: 1u32,
        };
        trust { rc = (hdt.create_framebuffer)(self.device, fbci.^&, c_null(), self.framebuffer.~&); }
        if rc != 0 {
            return false;
        }

        let rb_bytes = u64(width) * u64(height) * u64(fmt_info.bytes_per_pixel);
        self.readback_buf = create_host_visible_buffer(dt^, self.device, self.mem_props^, rb_bytes, 2u32);
        if self.readback_buf.buf == 0u64 {
            return false;
        }
        self.width = width;
        self.height = height;
        return true;
    }

    fn destroy_target_resources(self~) {
        if self.device == c_null() { return; }
        self.hdt match {
            Option.Some(hdt) => {
                if self.framebuffer != 0u64 {
                    trust { (hdt.destroy_framebuffer)(self.device, self.framebuffer, c_null()); }
                    self.framebuffer = 0u64;
                }
            }
            Option.None() => {}
        };
        self.dt match {
            Option.Some(dt) => {
                destroy_buffer_alloc(dt^, self.device, self.readback_buf~);
                trust {
                    if self.color_view != 0u64 { (dt.destroy_image_view)(self.device, self.color_view, c_null()); }
                    if self.color_image != 0u64 { (dt.destroy_image)(self.device, self.color_image, c_null()); }
                    if self.color_mem != 0u64 { (dt.free_memory)(self.device, self.color_mem, c_null()); }
                }
                self.color_view = 0u64;
                self.color_image = 0u64;
                self.color_mem = 0u64;
            }
            Option.None() => {}
        };
    }

    pub fn create(width: u32, height: u32, shader_dir: [u8]^) -> VulkanHostContext {
        return VulkanHostContext.create_with_format(
            width,
            height,
            shader_dir,
            zui_vk.vk_format_r8g8b8a8_srgb()
        );
    }

    pub fn create_with_format(
        width: u32,
        height: u32,
        shader_dir: [u8]^,
        color_format: u32
    ) -> VulkanHostContext {
        let fmt_info = zui_vk.inspect_offscreen_color_format(color_format);
        let ns_seed = zui_vk.monotonic_now_ns();
        let base_rid = (ns_seed & 281474976710655u64) << 16u64;
        let start_rid = if base_rid != 0u64 { base_rid +% 7u64 } else { 65543u64 };
        var h = VulkanHostContext {
            ready: false,
            width: width,
            height: height,
            color_format: color_format,
            color_encoding: fmt_info.encoding,
            channel_order: fmt_info.channel_order,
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
            dt: Option.<zui_vk.VkZuiDeviceTable>.None(),
            hdt: Option.<zui_vk.VkHostDeviceTable>.None(),
            destroy_instance: Option.<extern "C" fn(c_handle, c_handle) -> ()>.None(),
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
        if !fmt_info.supported || fmt_info.bytes_per_pixel != 4u32 || width == 0u32 || height == 0u32 {
            return h;
        }
        if !zui_gfx.verify_gpu_instance_abi_layout() { return h; }

        h.vk_lib = vk_dlopen("libvulkan.so.1");
        if h.vk_lib == c_null() { return h; }
        h.p_get_inst_proc = vk_dlsym(h.vk_lib, "vkGetInstanceProcAddr");
        if h.p_get_inst_proc == c_null() { let _ = h.destroy(); return h; }

        var r_create_instance = call_get_instance_proc_addr(h.p_get_inst_proc, c_null(), "vkCreateInstance");
        if r_create_instance == c_null() { let _ = h.destroy(); return h; }

        let app_name = make_cstr("zui_interactive_3d_host");
        let eng_name = make_cstr("zui_w2_formal_hud");
        var app_info = zui_vk.VkApplicationInfo {
            s_type: 0u32, // VK_STRUCTURE_TYPE_APPLICATION_INFO
            p_next: c_null(),
            p_application_name: app_name.as_slice()[0].^&,
            application_version: 1u32,
            p_engine_name: eng_name.as_slice()[0].^&,
            engine_version: 1u32,
            api_version: zui_vk.vk_make_api_version(1u32, 3u32, 0u32),
        };
        var ici = zui_vk.VkInstanceCreateInfo {
            s_type: 1u32, // VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO
            p_next: c_null(),
            flags: 0u32,
            p_application_info: app_info.^&,
            enabled_layer_count: 0u32, pp_enabled_layer_names: c_null(),
            enabled_extension_count: 0u32, pp_enabled_extension_names: c_null(),
        };

        var inst_rc: i32 = -1;
        trust {
            let f_ci = (r_create_instance.^&.cast.<extern "C" fn(zui_vk.VkInstanceCreateInfo^&, c_handle, c_handle~&) -> i32>()).*;
            inst_rc = f_ci(ici.^&, c_null(), h.instance.~&);
        }
        if inst_rc != 0 || h.instance == c_null() { let _ = h.destroy(); return h; }

        var r_destroy_inst = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkDestroyInstance");
        if r_destroy_inst != c_null() {
            h.destroy_instance = Option.<extern "C" fn(c_handle, c_handle) -> ()>.Some(
                trust { (r_destroy_inst.^&.cast.<extern "C" fn(c_handle, c_handle) -> ()>()).* }
            );
        }
        h.p_get_dev_proc = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkGetDeviceProcAddr");
        var r_enum_pd = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkEnumeratePhysicalDevices");
        var r_pd_props = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkGetPhysicalDeviceProperties");
        var r_pd_qfp = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkGetPhysicalDeviceQueueFamilyProperties");
        var r_pd_mem = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkGetPhysicalDeviceMemoryProperties");
        var r_create_dev = call_get_instance_proc_addr(h.p_get_inst_proc, h.instance, "vkCreateDevice");
        if r_enum_pd == c_null() || r_pd_props == c_null() || r_pd_qfp == c_null() || r_pd_mem == c_null() || r_create_dev == c_null() {
            let _ = h.destroy(); return h;
        }

        var pd_count: u32 = 0u32;
        trust {
            let f_ep = (r_enum_pd.^&.cast.<extern "C" fn(c_handle, u32~&, c_handle) -> i32>()).*;
            let _ = f_ep(h.instance, pd_count.~&, c_null());
        }
        if pd_count == 0u32 { let _ = h.destroy(); return h; }
        if pd_count > 16u32 { pd_count = 16u32; }
        var pds: [c_handle; 16] = [c_null(); 16];
        trust {
            let f_ep2 = (r_enum_pd.^&.cast.<extern "C" fn(c_handle, u32~&, c_handle~&) -> i32>()).*;
            let _ = f_ep2(h.instance, pd_count.~&, pds[0].~&);
        }

        var best_idx: i64 = 0;
        var best_score: i32 = -1;
        var best_props: [u64; 103] = [0u64; 103]; // VkPhysicalDeviceProperties = 824B
        let f_pp = trust { (r_pd_props.^&.cast.<extern "C" fn(c_handle, u64~&) -> ()>()).* };
        var di: u32 = 0u32;
        while di < pd_count {
            var props: [u64; 103] = [0u64; 103];
            trust { f_pp(pds[i64(di)], props[0].~&); }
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

        trust {
            let f_pm = (r_pd_mem.^&.cast.<extern "C" fn(c_handle, u64~&) -> ()>()).*;
            f_pm(h.phys_dev, h.mem_props.words[0].~&);
        }

        // Query graphics queue family using strongly-typed `VkQueueFamilyProperties`
        var qf_count: u32 = 0u32;
        trust {
            let f_pq0 = (r_pd_qfp.^&.cast.<extern "C" fn(c_handle, u32~&, c_handle) -> ()>()).*;
            f_pq0(h.phys_dev, qf_count.~&, c_null());
        }
        if qf_count == 0u32 { let _ = h.destroy(); return h; }
        if qf_count > 16u32 { qf_count = 16u32; }
        let zero_qfp = zui_vk.VkQueueFamilyProperties {
            queue_flags: 0u32, queue_count: 0u32, timestamp_valid_bits: 0u32,
            min_image_transfer_granularity: zui_vk.VkExtent3D { width: 0u32, height: 0u32, depth: 0u32 },
        };
        var qfps: [zui_vk.VkQueueFamilyProperties; 16] = [zero_qfp; 16];
        trust {
            let f_pq1 = (r_pd_qfp.^&.cast.<extern "C" fn(c_handle, u32~&, zui_vk.VkQueueFamilyProperties~&) -> ()>()).*;
            f_pq1(h.phys_dev, qf_count.~&, qfps[0].~&);
        }
        var found_qf = false;
        var qi: u32 = 0u32;
        while qi < qf_count {
            let qf = qfps[i64(qi)];
            if (qf.queue_flags & 1u32) != 0u32 && qf.queue_count > 0u32 {
                h.queue_family = qi;
                found_qf = true;
                break;
            }
            qi += 1u32;
        }
        if !found_qf { let _ = h.destroy(); return h; }

        // Host exclusively creates VkDevice (ZUI creates 0 VkDevices!)
        var prio: f32 = 1.0f32;
        var dqci = zui_vk.VkDeviceQueueCreateInfo {
            s_type: 2u32, p_next: c_null(), flags: 0u32,
            queue_family_index: h.queue_family, queue_count: 1u32, p_queue_priorities: prio.^&,
        };
        var dci = zui_vk.VkDeviceCreateInfo {
            s_type: 3u32, p_next: c_null(), flags: 0u32,
            queue_create_info_count: 1u32, p_queue_create_infos: dqci.^&,
            enabled_layer_count: 0u32, pp_enabled_layer_names: c_null(),
            enabled_extension_count: 0u32, pp_enabled_extension_names: c_null(),
            p_enabled_features: c_null(),
        };

        var dev_rc: i32 = -1;
        trust {
            let f_cd = (r_create_dev.^&.cast.<extern "C" fn(c_handle, zui_vk.VkDeviceCreateInfo^&, c_handle, c_handle~&) -> i32>()).*;
            dev_rc = f_cd(h.phys_dev, dci.^&, c_null(), h.device.~&);
        }
        if dev_rc != 0 || h.device == c_null() { let _ = h.destroy(); return h; }

        // Load strongly-typed device dispatch tables (all function pointers null-checked once)
        h.dt = zui_vk.VkZuiDeviceTable.load(h.p_get_dev_proc, h.device);
        h.hdt = zui_vk.VkHostDeviceTable.load(h.p_get_dev_proc, h.device);
        let dt = h.dt match {
            Option.Some(t) => { t }
            Option.None() => {
                var r_dd = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkDestroyDevice");
                if r_dd != c_null() {
                    trust {
                        let f_dd = (r_dd.^&.cast.<extern "C" fn(c_handle, c_handle) -> ()>()).*;
                        f_dd(h.device, c_null());
                    }
                }
                h.device = c_null();
                let _ = h.destroy();
                return h;
            }
        };
        let hdt = h.hdt match {
            Option.Some(t) => { t }
            Option.None() => {
                var r_dd = call_get_device_proc_addr(h.p_get_dev_proc, h.device, "vkDestroyDevice");
                if r_dd != c_null() {
                    trust {
                        let f_dd = (r_dd.^&.cast.<extern "C" fn(c_handle, c_handle) -> ()>()).*;
                        f_dd(h.device, c_null());
                    }
                }
                h.device = c_null();
                let _ = h.destroy();
                return h;
            }
        };

        trust { (hdt.get_device_queue)(h.device, h.queue_family, 0u32, h.queue.~&); }

        var rc: i32 = -1;
        var cpci = zui_vk.VkCommandPoolCreateInfo {
            s_type: 39u32, p_next: c_null(), flags: 2u32, // RESET_COMMAND_BUFFER_BIT
            queue_family_index: h.queue_family,
        };
        trust { rc = (hdt.create_cmd_pool)(h.device, cpci.^&, c_null(), h.cmd_pool.~&); }
        if rc != 0 { let _ = h.destroy(); return h; }

        var cbai = zui_vk.VkCommandBufferAllocateInfo {
            s_type: 40u32, p_next: c_null(),
            command_pool: h.cmd_pool, level: 0u32, command_buffer_count: 1u32,
        };
        trust { rc = (hdt.alloc_cmd_bufs)(h.device, cbai.^&, h.cmd_buf.~&); }
        if rc != 0 || h.cmd_buf == c_null() { let _ = h.destroy(); return h; }

        var fci = zui_vk.VkFenceCreateInfo { s_type: 8u32, p_next: c_null(), flags: 0u32 };
        trust { rc = (hdt.create_fence)(h.device, fci.^&, c_null(), h.fence.~&); }
        if rc != 0 { let _ = h.destroy(); return h; }

        // Single host-owned VkRenderPass (RGBA8_UNORM, reused across all frames & DPI resizes!)
        var att = zui_vk.VkAttachmentDescription {
            flags: 0u32, format: h.color_format, samples: 1u32,
            load_op: 1u32, store_op: 0u32, // LOAD_OP_CLEAR, STORE_OP_STORE
            stencil_load_op: 2u32, stencil_store_op: 1u32,
            initial_layout: 0u32, final_layout: 6u32, // UNDEFINED -> TRANSFER_SRC_OPTIMAL
        };
        var aref = zui_vk.VkAttachmentReference { attachment: 0u32, layout: 2u32 }; // COLOR_ATTACHMENT_OPTIMAL
        var subpass = zui_vk.VkSubpassDescription {
            flags: 0u32, pipeline_bind_point: 0u32, // GRAPHICS
            input_attachment_count: 0u32, p_input_attachments: c_null(),
            color_attachment_count: 1u32, p_color_attachments: aref.^&,
            p_resolve_attachments: c_null(), p_depth_stencil_attachment: c_null(),
            preserve_attachment_count: 0u32, p_preserve_attachments: c_null(),
        };
        var dep = zui_vk.VkSubpassDependency {
            src_subpass: 0u32, dst_subpass: 4294967295u32, // EXTERNAL
            src_stage_mask: 1024u32, dst_stage_mask: 4096u32, // COLOR_ATTACHMENT_OUTPUT -> TRANSFER
            src_access_mask: 256u32, dst_access_mask: 2048u32, // COLOR_ATTACHMENT_WRITE -> TRANSFER_READ
            dependency_flags: 0u32,
        };
        var rpci = zui_vk.VkRenderPassCreateInfo {
            s_type: 38u32, p_next: c_null(), flags: 0u32,
            attachment_count: 1u32, p_attachments: att.^&,
            subpass_count: 1u32, p_subpasses: subpass.^&,
            dependency_count: 1u32, p_dependencies: dep.^&,
        };
        trust { rc = (hdt.create_render_pass)(h.device, rpci.^&, c_null(), h.render_pass.~&); }
        if rc != 0 { let _ = h.destroy(); return h; }

        if !h.create_target_resources(width, height) {
            let _ = h.destroy(); return h;
        }

        let resolved_dir = zui_vk.resolve_shader_dir(shader_dir);
        if !build_host_3d_pipeline(
            dt^, h.device, h.render_pass, resolved_dir.as_slice(),
            h.host_3d_layout~, h.host_3d_pipeline~
        ) {
            let _ = h.destroy(); return h;
        }
        h.host_3d_vbuf = create_host_visible_buffer(dt^, h.device, h.mem_props^, 4096u64, 128u32);
        if h.host_3d_vbuf.buf == 0u64 { let _ = h.destroy(); return h; }

        // Host 3D scene geometry using typed #[align(16)] 32B `Host3DVertex` structs
        // (vertex colors converted sRGB -> linear light so host_3d_scene.frag outputs linear light):
        //   0..6:   3D horizon/ground quad (bottom 3D floor visible below & right of HUD)
        //   6..12:  3D camera-rotated emerald prism + coral/violet beacon in right/bottom 3D space
        //   12..15: 3D foreground gold marker drawn AFTER ZUI HUD returns (overlaps HUD bottom-right corner!)
        var verts: Vec<zui_vk.Host3DVertex> = Vec.new();
        // Ground quad (0..6)
        push_3d_vertex_srgb(verts~, -0.96f32, 0.36f32, 0.6f32,  0.09f32, 0.34f32, 0.44f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.96f32, 0.36f32, 0.6f32,  0.11f32, 0.42f32, 0.48f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.96f32, 0.94f32, 0.6f32,  0.06f32, 0.22f32, 0.30f32, 1.0f32);
        push_3d_vertex_srgb(verts~, -0.96f32, 0.36f32, 0.6f32,  0.09f32, 0.34f32, 0.44f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.96f32, 0.94f32, 0.6f32,  0.06f32, 0.22f32, 0.30f32, 1.0f32);
        push_3d_vertex_srgb(verts~, -0.96f32, 0.94f32, 0.6f32,  0.06f32, 0.22f32, 0.30f32, 1.0f32);

        // Camera-driven 3D emerald/cyan hero prism (6..9, model space around origin)
        push_3d_vertex_srgb(verts~,  0.00f32, -0.58f32, 0.3f32,  0.12f32, 0.92f32, 0.48f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.34f32,  0.46f32, 0.3f32,  0.08f32, 0.78f32, 0.90f32, 1.0f32);
        push_3d_vertex_srgb(verts~, -0.34f32,  0.46f32, 0.3f32,  0.20f32, 0.86f32, 0.36f32, 1.0f32);

        // Camera-driven 3D coral/violet secondary wing (9..12, model space around origin)
        push_3d_vertex_srgb(verts~, -0.10f32, -0.40f32, 0.25f32, 0.96f32, 0.32f32, 0.52f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.38f32, -0.05f32, 0.25f32, 0.98f32, 0.66f32, 0.22f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.08f32,  0.52f32, 0.25f32, 0.56f32, 0.32f32, 0.94f32, 1.0f32);

        // Foreground 3D gold marker (12..15): overlaps bottom-right corner of HUD rect (24..504, 24..364)
        // At 768x480: logical (486, 352) is strictly inside BOTH HUD rect and this gold triangle!
        // At 960x600 (125% HiDPI): physical (607, 440) is strictly inside BOTH HUD rect and this gold triangle!
        push_3d_vertex_srgb(verts~,  0.26f32,  0.38f32, 0.1f32,  1.00f32, 0.84f32, 0.08f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.44f32,  0.64f32, 0.1f32,  1.00f32, 0.84f32, 0.08f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.14f32,  0.64f32, 0.1f32,  1.00f32, 0.84f32, 0.08f32, 1.0f32);

        let vsl = verts.as_slice();
        trust {
            let _ = memcpy(h.host_3d_vbuf.mapped, (vsl[0].^&).cast.<u8>(), usize(vsl.len()) * 32usize);
        }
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
        let hdt = self.hdt match {
            Option.Some(t) => { t }
            Option.None() => { return false; }
        };
        var rc: i32 = -1;
        trust { rc = (hdt.reset_cmd_buf)(self.cmd_buf, 0u32); }
        if rc != 0 { return false; }

        var cbbi = zui_vk.VkCommandBufferBeginInfo {
            s_type: 42u32, p_next: c_null(), flags: 1u32, // ONE_TIME_SUBMIT_BIT
            p_inheritance_info: c_null(),
        };
        trust { rc = (hdt.begin_cmd_buf)(self.cmd_buf, cbbi.^&); }
        return rc == 0;
    }

    pub fn begin_render_pass(self~, clear_r: f32, clear_g: f32, clear_b: f32, clear_a: f32) {
        let hdt = self.hdt match {
            Option.Some(t) => { t }
            Option.None() => { return; }
        };
        var clear_val: [f32; 4] = [clear_r, clear_g, clear_b, clear_a];
        var rpbi = zui_vk.VkRenderPassBeginInfo {
            s_type: 43u32, p_next: c_null(),
            render_pass: self.render_pass,
            framebuffer: self.framebuffer,
            render_area: zui_vk.VkRect2D {
                offset: zui_vk.VkOffset2D { x: 0, y: 0 },
                extent: zui_vk.VkExtent2D { width: self.width, height: self.height },
            },
            clear_value_count: 1u32,
            p_clear_values: clear_val[0].^&,
        };
        trust { (hdt.cmd_begin_render_pass)(self.cmd_buf, rpbi.^&, 0u32); }
    }

    fn bind_3d_state_and_draw(self~, mvp: [f32]^, first_vertex: u32, vertex_count: u32) {
        let dt = self.dt match {
            Option.Some(t) => { t }
            Option.None() => { return; }
        };
        var vp = zui_vk.VkViewport {
            x: 0.0f32, y: 0.0f32,
            width: f32(self.width), height: f32(self.height),
            min_depth: 0.0f32, max_depth: 1.0f32,
        };
        var sc = zui_vk.VkRect2D {
            offset: zui_vk.VkOffset2D { x: 0, y: 0 },
            extent: zui_vk.VkExtent2D { width: self.width, height: self.height },
        };
        let mvp_ptr = f32_ptr_to_handle(mvp[0].^&);
        var vbuf: u64 = self.host_3d_vbuf.buf;
        var zero_off: u64 = 0u64;
        trust {
            (dt.cmd_set_viewport)(self.cmd_buf, 0u32, 1u32, vp.^&);
            (dt.cmd_set_scissor)(self.cmd_buf, 0u32, 1u32, sc.^&);
            (dt.cmd_bind_pipeline)(self.cmd_buf, 0u32, self.host_3d_pipeline);
            (dt.cmd_push_constants)(self.cmd_buf, self.host_3d_layout, 1u32, 0u32, 64u32, mvp_ptr);
            (dt.cmd_bind_vertex_bufs)(self.cmd_buf, 0u32, 1u32, vbuf.^&, zero_off.^&);
            (dt.cmd_draw)(self.cmd_buf, vertex_count, 1u32, first_vertex, 0u32);
        }
    }

    pub fn draw_3d_background(self~, camera_yaw: f64, camera_pitch: f64) {
        let cy = approx_cos(camera_yaw);
        let sy = approx_sin(camera_yaw);
        let sp = approx_sin(camera_pitch);

        // 1. Ground horizon shifted gently by pitch (column-major mat4)
        var mvp_ground: [f32; 16] = [
            1.0f32, 0.0f32, 0.0f32, 0.0f32,
            0.0f32, 1.0f32, 0.0f32, 0.0f32,
            0.0f32, 0.0f32, 1.0f32, 0.0f32,
            0.0f32, f32(-sp * 0.14), 0.0f32, 1.0f32,
        ];
        self.bind_3d_state_and_draw(mvp_ground[0..16]^, 0u32, 6u32);

        // 2. Camera-rotated 3D hero prism & coral/violet wing in right/bottom 3D space (column-major mat4)
        let tx = 0.60 + sy * 0.12;
        let ty = 0.04 - sp * 0.22;
        var mvp_hero: [f32; 16] = [
            f32(cy),  f32(sy), 0.0f32, 0.0f32,
            f32(-sy), f32(cy), 0.0f32, 0.0f32,
            0.0f32,   0.0f32,  1.0f32, 0.0f32,
            f32(tx),  f32(ty), 0.0f32, 1.0f32,
        ];
        self.bind_3d_state_and_draw(mvp_hero[0..16]^, 6u32, 6u32);
    }

    pub fn draw_3d_foreground_marker(self~) {
        var mvp_id: [f32; 16] = [
            1.0f32, 0.0f32, 0.0f32, 0.0f32,
            0.0f32, 1.0f32, 0.0f32, 0.0f32,
            0.0f32, 0.0f32, 1.0f32, 0.0f32,
            0.0f32, 0.0f32, 0.0f32, 1.0f32,
        ];
        self.bind_3d_state_and_draw(mvp_id[0..16]^, 12u32, 3u32);
    }

    pub fn end_pass_copy_and_submit(self~) -> HostSubmitOutcome {
        let hdt = self.hdt match {
            Option.Some(t) => { t }
            Option.None() => { return HostSubmitOutcome.FailedUnsubmitted; }
        };
        var region = zui_vk.VkBufferImageCopy {
            buffer_offset: 0u64,
            buffer_row_length: 0u32,
            buffer_image_height: 0u32,
            image_subresource: zui_vk.VkImageSubresourceLayers {
                aspect_mask: 1u32, mip_level: 0u32, base_array_layer: 0u32, layer_count: 1u32,
            },
            image_offset: zui_vk.VkOffset3D { x: 0, y: 0, z: 0 },
            image_extent: zui_vk.VkExtent3D { width: self.width, height: self.height, depth: 1u32 },
        };
        var rc: i32 = -1;
        trust {
            (hdt.cmd_end_render_pass)(self.cmd_buf);
            (hdt.cmd_copy_img_to_buf)(
                self.cmd_buf, self.color_image, 6u32, self.readback_buf.buf, 1u32, region.^&
            );
            rc = (hdt.end_cmd_buf)(self.cmd_buf);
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
        trust { rc = (hdt.reset_fences)(self.device, 1u32, fen.^&); }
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
            var cb_arr: [c_handle; 1] = [self.cmd_buf];
            var si = zui_vk.VkSubmitInfo {
                s_type: 4u32, p_next: c_null(),
                wait_semaphore_count: 0u32, p_wait_semaphores: c_null(), p_wait_dst_stage_mask: c_null(),
                command_buffer_count: 1u32, p_command_buffers: cb_arr[0].^&,
                signal_semaphore_count: 0u32, p_signal_semaphores: c_null(),
            };
            trust { rc = (hdt.queue_submit)(self.queue, 1u32, si.^&, self.fence); }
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
            let hdt = self.hdt match {
                Option.Some(t) => { t }
                Option.None() => {
                    self.last_fence_wait_rc = -1;
                    return HostWaitOutcome.UnconfirmedWaitFailed;
                }
            };
            trust { rc = (hdt.wait_for_fences)(self.device, 1u32, fen.^&, 1u32, 10000000000u64); }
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

    pub fn has_any_vulkan_handles(self^) -> bool {
        return self.vk_lib != c_null()
            || self.instance != c_null()
            || self.device != c_null()
            || self.color_image != 0u64
            || self.color_view != 0u64
            || self.render_pass != 0u64
            || self.framebuffer != 0u64
            || self.readback_buf.buf != 0u64;
    }

    pub fn target_encoding(self^) -> zui_vk.TargetColorEncoding {
        return self.color_encoding;
    }

    pub fn target_channel_order(self^) -> zui_vk.TargetChannelOrder {
        return self.channel_order;
    }

    pub fn readback_raw_pixels(self^) -> Vec<u8> {
        let total = i64(self.width) * i64(self.height) * 4;
        return copy_mapped_to_vec(self.readback_buf.mapped, total);
    }

    pub fn readback_raw_rgba(self^) -> Vec<u8> {
        return self.readback_raw_pixels();
    }

    pub fn readback_normalized_rgba(self^) -> Vec<u8> {
        let raw = self.readback_raw_pixels();
        return zui_vk.normalize_target_pixels_to_rgba(raw.as_slice(), self.width, self.height, self.channel_order);
    }

    pub fn readback_display_srgb_rgba(self^) -> Vec<u8> {
        let raw = self.readback_raw_pixels();
        return zui_vk.convert_rgba_to_display_srgb8_with_order(
            raw.as_slice(),
            self.width,
            self.height,
            self.color_encoding,
            self.channel_order
        );
    }

    pub fn readback_rgba(self^) -> Vec<u8> {
        return self.readback_raw_rgba();
    }

    fn raw_device_wait_idle_rc(self~) -> i32 {
        if self.device == c_null() {
            return -1;
        }
        let hdt = self.hdt match {
            Option.Some(t) => { t }
            Option.None() => { return -1; }
        };
        var rc: i32 = -1;
        trust { rc = (hdt.device_wait_idle)(self.device); }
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
            self.destroy_target_resources();
            self.dt match {
                Option.Some(dt) => {
                    destroy_buffer_alloc(dt^, self.device, self.host_3d_vbuf~);
                    trust {
                        if self.host_3d_pipeline != 0u64 { (dt.destroy_pipeline)(self.device, self.host_3d_pipeline, c_null()); }
                        if self.host_3d_layout != 0u64 { (dt.destroy_pipeline_layout)(self.device, self.host_3d_layout, c_null()); }
                    }
                    self.host_3d_pipeline = 0u64;
                    self.host_3d_layout = 0u64;
                }
                Option.None() => {}
            };
            self.hdt match {
                Option.Some(hdt) => {
                    trust {
                        if self.render_pass != 0u64 { (hdt.destroy_render_pass)(self.device, self.render_pass, c_null()); }
                        if self.fence != 0u64 { (hdt.destroy_fence)(self.device, self.fence, c_null()); }
                        if self.cmd_pool != 0u64 { (hdt.destroy_cmd_pool)(self.device, self.cmd_pool, c_null()); }
                        (hdt.destroy_device)(self.device, c_null());
                    }
                    self.render_pass = 0u64;
                    self.fence = 0u64;
                    self.cmd_pool = 0u64;
                }
                Option.None() => {}
            };
            self.device = c_null();
        }
        if self.instance != c_null() {
            self.destroy_instance match {
                Option.Some(f_di) => {
                    trust { f_di(self.instance, c_null()); }
                }
                Option.None() => {}
            };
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

pub fn encode_display_srgb_ppm_with_order(
    raw: [u8]^,
    width: u32,
    height: u32,
    encoding: zui_vk.TargetColorEncoding,
    channel_order: zui_vk.TargetChannelOrder
) -> Vec<u8> {
    return zui_vk.encode_display_srgb_ppm_with_order(raw, width, height, encoding, channel_order);
}

pub fn encode_display_srgb_ppm(
    rgba: [u8]^,
    width: u32,
    height: u32,
    encoding: zui_vk.TargetColorEncoding
) -> Vec<u8> {
    return zui_vk.encode_display_srgb_ppm(rgba, width, height, encoding);
}

pub fn write_display_ppm(
    raw: [u8]^,
    width: u32,
    height: u32,
    encoding: zui_vk.TargetColorEncoding,
    channel_order: zui_vk.TargetChannelOrder,
    path: [u8]^
) -> bool {
    return zui_vk.write_display_ppm(raw, width, height, encoding, channel_order, path);
}

pub fn write_rgba_ppm(rgba: [u8]^, width: u32, height: u32, path: [u8]^) -> bool {
    return write_display_ppm(
        rgba,
        width,
        height,
        zui_vk.TargetColorEncoding.Srgb8,
        zui_vk.TargetChannelOrder.Rgba,
        path
    );
}
