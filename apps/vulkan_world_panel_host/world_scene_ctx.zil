// Host-Owned Vulkan 1.3 Two-Pass 3D World-Space UI Context (`WorldSceneContext`)
// for `apps/vulkan_world_panel_host`:
//   - Host exclusively owns VkInstance, VkPhysicalDevice, VkDevice, VkQueue, VkCommandPool,
//     VkCommandBuffer, VkFence, Pass 1 (`VkSampleableUiTarget`, 560x420 R8G8B8A8_SRGB,
//     finalLayout = SHADER_READ_ONLY_OPTIMAL), and Pass 2 (768x480 R8G8B8A8_SRGB color +
//     D32_SFLOAT depth target with hardware VK_COMPARE_OP_LESS depth testing).
//   - Pass 1 borrows `ZuiVulkanRenderer` (0 ZUI devices, 0 ZUI queue submits, 0 ZUI pass ends)
//     to render the exact shared `zui_settings_panel.SettingsWorkbench` into the sampleable texture.
//   - Pass 2 samples Pass 1's texture directly in-place (ZERO extra copy) onto an angled 3D
//     world-space panel quad behind a real 3D copper occluder pillar, drawing the pillar BEFORE
//     the panel so hardware D32_SFLOAT depth testing is strictly falsifiable.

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

fn u64_ptr_to_handle(p: u64^&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn f32_ptr_to_handle(p: f32^&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn att_ref_ptr_to_handle(p: zui_vk.VkAttachmentReference^&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
}

fn ds_state_ptr_to_handle(p: zui_vk.VkPipelineDepthStencilStateCreateInfo^&) -> c_handle {
    var x = p;
    trust { return (x.^&.cast.<c_handle>()).*; }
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

struct WorldBufAlloc {
    buf: u64,
    mem: u64,
    mapped: c_handle,
    size: u64,
}

impl WorldBufAlloc {
    fn empty() -> WorldBufAlloc {
        return WorldBufAlloc { buf: 0u64, mem: 0u64, mapped: c_null(), size: 0u64 };
    }
}

fn create_host_visible_buffer(
    dt: zui_vk.VkZuiDeviceTable^,
    dev: c_handle,
    mem_props: zui_vk.VkMemoryPropsRaw^,
    size: u64,
    usage: u32
) -> WorldBufAlloc {
    var bci = zui_vk.VkBufferCreateInfo {
        s_type: 12u32,
        p_next: c_null(),
        flags: 0u32,
        size: size,
        usage: usage,
        sharing_mode: 0u32,
        queue_family_index_count: 0u32,
        p_queue_family_indices: c_null(),
    };
    var buf: u64 = 0u64;
    var rc: i32 = -1;
    trust { rc = (dt.create_buffer)(dev, bci.^&, c_null(), buf.~&); }
    if rc != 0 { return WorldBufAlloc.empty(); }

    var reqs = zui_vk.VkMemoryRequirements { size: 0u64, alignment: 0u64, memory_type_bits: 0u32 };
    trust { (dt.get_buf_mem_reqs)(dev, buf, reqs.~&); }
    let mem_idx = mem_props.find_memory_type(reqs.memory_type_bits, 6u32);
    if mem_idx < 0 {
        trust { (dt.destroy_buffer)(dev, buf, c_null()); }
        return WorldBufAlloc.empty();
    }
    var mai = zui_vk.VkMemoryAllocateInfo {
        s_type: 5u32,
        p_next: c_null(),
        allocation_size: reqs.size,
        memory_type_index: u32(mem_idx),
    };
    var mem: u64 = 0u64;
    trust { rc = (dt.alloc_memory)(dev, mai.^&, c_null(), mem.~&); }
    if rc != 0 {
        trust { (dt.destroy_buffer)(dev, buf, c_null()); }
        return WorldBufAlloc.empty();
    }
    trust { rc = (dt.bind_buf_mem)(dev, buf, mem, 0u64); }
    if rc != 0 {
        trust {
            (dt.free_memory)(dev, mem, c_null());
            (dt.destroy_buffer)(dev, buf, c_null());
        }
        return WorldBufAlloc.empty();
    }
    var mapped: c_handle = c_null();
    trust { rc = (dt.map_memory)(dev, mem, 0u64, reqs.size, 0u32, mapped.~&); }
    if rc != 0 {
        trust {
            (dt.free_memory)(dev, mem, c_null());
            (dt.destroy_buffer)(dev, buf, c_null());
        }
        return WorldBufAlloc.empty();
    }
    return WorldBufAlloc { buf: buf, mem: mem, mapped: mapped, size: size };
}

fn destroy_buffer_alloc(dt: zui_vk.VkZuiDeviceTable^, dev: c_handle, a: WorldBufAlloc~) {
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
    if spv.len() < 20 || (spv.len() % 4) != 0 { return 0u64; }
    let sl = spv.as_slice();
    if zui_gfx.read_packed_u32_le(sl, 0) != 119734787u32 { return 0u64; }
    let code_ptr = trust { (sl[0].^&).cast.<u32>() };
    var smci = zui_vk.VkShaderModuleCreateInfo {
        s_type: 16u32,
        p_next: c_null(),
        flags: 0u32,
        code_size: usize(sl.len()),
        p_code: code_ptr,
    };
    var module: u64 = 0u64;
    var rc: i32 = -1;
    trust { rc = (dt.create_shader_module)(dev, smci.^&, c_null(), module.~&); }
    if rc != 0 { return 0u64; }
    return module;
}

fn push_v_srgb(
    out: Vec<zui_vk.WorldPanel3DVertex>~,
    p: zui_gfx.Vec3,
    sr: u8,
    sg: u8,
    sb: u8,
    u: f32,
    v: f32
) {
    out.push(zui_vk.WorldPanel3DVertex {
        x: f32(p.x),
        y: f32(p.y),
        z: f32(p.z),
        _pad0: 0.0f32,
        r: zui_abi.srgb_u8_to_linear(sr),
        g: zui_abi.srgb_u8_to_linear(sg),
        b: zui_abi.srgb_u8_to_linear(sb),
        a: 1.0f32,
        u: u,
        v: v,
        _pad1: 0.0f32,
        _pad2: 0.0f32,
    });
}

fn push_quad_srgb(
    out: Vec<zui_vk.WorldPanel3DVertex>~,
    p0: zui_gfx.Vec3,
    p1: zui_gfx.Vec3,
    p2: zui_gfx.Vec3,
    p3: zui_gfx.Vec3,
    sr: u8,
    sg: u8,
    sb: u8
) {
    // Two triangles: (p0, p1, p2) and (p0, p2, p3)
    push_v_srgb(out, p0, sr, sg, sb, 0.0f32, 0.0f32);
    push_v_srgb(out, p1, sr, sg, sb, 1.0f32, 0.0f32);
    push_v_srgb(out, p2, sr, sg, sb, 1.0f32, 1.0f32);
    push_v_srgb(out, p0, sr, sg, sb, 0.0f32, 0.0f32);
    push_v_srgb(out, p2, sr, sg, sb, 1.0f32, 1.0f32);
    push_v_srgb(out, p3, sr, sg, sb, 0.0f32, 1.0f32);
}

fn push_aabb_mesh(out: Vec<zui_vk.WorldPanel3DVertex>~, b: zui_gfx.Aabb3) {
    let x0 = b.min.x; let y0 = b.min.y; let z0 = b.min.z;
    let x1 = b.max.x; let y1 = b.max.y; let z1 = b.max.z;

    // Front (+Z): bright warm copper sRGB (235, 118, 42)
    push_quad_srgb(
        out,
        zui_gfx.Vec3.new(x0, y1, z1),
        zui_gfx.Vec3.new(x1, y1, z1),
        zui_gfx.Vec3.new(x1, y0, z1),
        zui_gfx.Vec3.new(x0, y0, z1),
        235u8, 118u8, 42u8
    );
    // Back (-Z): deep copper sRGB (140, 62, 22)
    push_quad_srgb(
        out,
        zui_gfx.Vec3.new(x1, y1, z0),
        zui_gfx.Vec3.new(x0, y1, z0),
        zui_gfx.Vec3.new(x0, y0, z0),
        zui_gfx.Vec3.new(x1, y0, z0),
        140u8, 62u8, 22u8
    );
    // Right (+X): warm shaded copper sRGB (195, 92, 32)
    push_quad_srgb(
        out,
        zui_gfx.Vec3.new(x1, y1, z1),
        zui_gfx.Vec3.new(x1, y1, z0),
        zui_gfx.Vec3.new(x1, y0, z0),
        zui_gfx.Vec3.new(x1, y0, z1),
        195u8, 92u8, 32u8
    );
    // Left (-X): shaded copper sRGB (175, 82, 28)
    push_quad_srgb(
        out,
        zui_gfx.Vec3.new(x0, y1, z0),
        zui_gfx.Vec3.new(x0, y1, z1),
        zui_gfx.Vec3.new(x0, y0, z1),
        zui_gfx.Vec3.new(x0, y0, z0),
        175u8, 82u8, 28u8
    );
    // Top (+Y): sunlit copper sRGB (250, 148, 68)
    push_quad_srgb(
        out,
        zui_gfx.Vec3.new(x0, y1, z0),
        zui_gfx.Vec3.new(x1, y1, z0),
        zui_gfx.Vec3.new(x1, y1, z1),
        zui_gfx.Vec3.new(x0, y1, z1),
        250u8, 148u8, 68u8
    );
    // Bottom (-Y): dark copper sRGB (110, 48, 18)
    push_quad_srgb(
        out,
        zui_gfx.Vec3.new(x0, y0, z1),
        zui_gfx.Vec3.new(x1, y0, z1),
        zui_gfx.Vec3.new(x1, y0, z0),
        zui_gfx.Vec3.new(x0, y0, z0),
        110u8, 48u8, 18u8
    );
}

fn push_textured_panel_quad(out: Vec<zui_vk.WorldPanel3DVertex>~, panel: zui_gfx.WorldPanel3D) {
    let tl = panel.uv_to_world(0.0, 0.0);
    let tr = panel.uv_to_world(1.0, 0.0);
    let br = panel.uv_to_world(1.0, 1.0);
    let bl = panel.uv_to_world(0.0, 1.0);
    // Linear white tint (1, 1, 1, 1) so sampled UI texture renders verbatim!
    push_v_srgb(out, tl, 255u8, 255u8, 255u8, 0.0f32, 0.0f32);
    push_v_srgb(out, tr, 255u8, 255u8, 255u8, 1.0f32, 0.0f32);
    push_v_srgb(out, br, 255u8, 255u8, 255u8, 1.0f32, 1.0f32);
    push_v_srgb(out, tl, 255u8, 255u8, 255u8, 0.0f32, 0.0f32);
    push_v_srgb(out, br, 255u8, 255u8, 255u8, 1.0f32, 1.0f32);
    push_v_srgb(out, bl, 255u8, 255u8, 255u8, 0.0f32, 1.0f32);
}

fn build_world_panel_3d_pipeline(
    dt: zui_vk.VkZuiDeviceTable^,
    dev: c_handle,
    render_pass: u64,
    desc_set_layout: u64,
    shader_dir: [u8]^,
    out_layout: u64~,
    out_pipe: u64~
) -> bool {
    let vs_mod = create_shader_module_from_file(dt, dev, join_path(shader_dir, "world_panel_3d.vert.spv").as_slice());
    let fs_mod = create_shader_module_from_file(dt, dev, join_path(shader_dir, "world_panel_3d.frag.spv").as_slice());
    if vs_mod == 0u64 || fs_mod == 0u64 {
        trust {
            if vs_mod != 0u64 { (dt.destroy_shader_module)(dev, vs_mod, c_null()); }
            if fs_mod != 0u64 { (dt.destroy_shader_module)(dev, fs_mod, c_null()); }
        }
        return false;
    }

    // Push constants: 80 bytes (mat4 mvp 64B + vec4 mode_params 16B) in VERTEX | FRAGMENT (17)
    var pcr = zui_vk.VkPushConstantRange { stage_flags: 17u32, offset: 0u32, size: 80u32 };
    var dsl_arr: [u64; 1] = [desc_set_layout];
    var plci = zui_vk.VkPipelineLayoutCreateInfo {
        s_type: 30u32,
        p_next: c_null(),
        flags: 0u32,
        set_layout_count: 1u32,
        p_set_layouts: u64_ptr_to_handle(dsl_arr[0].^&),
        push_constant_range_count: 1u32,
        p_push_constant_ranges: pcr.^&,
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

    // Vertex binding 0: 48B stride matching `WorldPanel3DVertex`
    var vbind = zui_vk.VkVertexInputBindingDescription { binding: 0u32, stride: 48u32, input_rate: 0u32 };
    var vattrs: [zui_vk.VkVertexInputAttributeDescription; 3] = [
        zui_vk.VkVertexInputAttributeDescription { location: 0u32, binding: 0u32, format: zui_vk.vk_format_r32g32b32_sfloat(), offset: 0u32 },
        zui_vk.VkVertexInputAttributeDescription { location: 1u32, binding: 0u32, format: zui_vk.vk_format_r32g32b32a32_sfloat(), offset: 16u32 },
        zui_vk.VkVertexInputAttributeDescription { location: 2u32, binding: 0u32, format: zui_vk.vk_format_r32g32_sfloat(), offset: 32u32 },
    ];
    var vi = zui_vk.VkPipelineVertexInputStateCreateInfo {
        s_type: 19u32, p_next: c_null(), flags: 0u32,
        vertex_binding_description_count: 1u32, p_vertex_binding_descriptions: vbind.^&,
        vertex_attribute_description_count: 3u32, p_vertex_attribute_descriptions: vattrs[0].^&,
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
    // Hardware VK_FORMAT_D32_SFLOAT depth testing enabled (`VK_COMPARE_OP_LESS = 1`, depth write enabled)!
    var ds = zui_vk.VkPipelineDepthStencilStateCreateInfo {
        s_type: 25u32,
        p_next: c_null(),
        flags: 0u32,
        depth_test_enable: 1u32,
        depth_write_enable: 1u32,
        depth_compare_op: 1u32, // VK_COMPARE_OP_LESS
        depth_bounds_test_enable: 0u32,
        stencil_test_enable: 0u32,
        front: zui_vk.VkStencilOpState.zero(),
        back: zui_vk.VkStencilOpState.zero(),
        min_depth_bounds: 0.0f32,
        max_depth_bounds: 1.0f32,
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
        p_depth_stencil_state: ds_state_ptr_to_handle(ds.^&),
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

pub struct WorldSceneContext {
    pub ready: bool,
    pub ui_width: u32,
    pub ui_height: u32,
    pub scene_width: u32,
    pub scene_height: u32,
    pub color_format: u32,
    pub color_encoding: zui_vk.TargetColorEncoding,
    pub channel_order: zui_vk.TargetChannelOrder,
    pub adapter: zui_vk.VulkanAdapterInfo,
    pub host_queue_submits: u64,
    pub destroyed_vulkan_handles: bool,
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

    // Pass 1: Host-owned sampleable UI texture target (`SHADER_READ_ONLY_OPTIMAL` finalLayout)
    pub ui_target: zui_vk.VkSampleableUiTarget,

    // Pass 2: Host-owned 3D scene color + D32_SFLOAT depth target + readback buffer
    scene_color_image: u64,
    scene_color_mem: u64,
    scene_color_view: u64,
    scene_depth_image: u64,
    scene_depth_mem: u64,
    scene_depth_view: u64,
    scene_render_pass: u64,
    scene_framebuffer: u64,
    readback_buf: WorldBufAlloc,

    // Pass 2 3D textured panel + occluder pipeline & vertex buffer
    world_desc_set_layout: u64,
    world_desc_pool: u64,
    world_desc_set: u64,
    world_pipe_layout: u64,
    world_pipeline: u64,
    world_vbuf: WorldBufAlloc,
}

impl WorldSceneContext {
    pub fn create(
        ui_width: u32,
        ui_height: u32,
        scene_width: u32,
        scene_height: u32,
        panel: zui_gfx.WorldPanel3D,
        occluder: zui_gfx.Aabb3,
        shader_dir: [u8]^
    ) -> WorldSceneContext {
        let color_format = zui_vk.vk_format_r8g8b8a8_srgb();
        let fmt_q = zui_vk.query_offscreen_color_format(color_format);
        let ns_seed = zui_vk.monotonic_now_ns();
        let base_rid = (ns_seed & 281474976710655u64) << 16u64;
        let start_rid = if base_rid != 0u64 { base_rid +% 1u64 } else { 65537u64 };

        var ctx = WorldSceneContext {
            ready: false,
            ui_width: ui_width,
            ui_height: ui_height,
            scene_width: scene_width,
            scene_height: scene_height,
            color_format: color_format,
            color_encoding: fmt_q.encoding,
            channel_order: fmt_q.channel_order,
            adapter: zui_vk.VulkanAdapterInfo.empty(),
            host_queue_submits: 0u64,
            destroyed_vulkan_handles: false,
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
            ui_target: zui_vk.VkSampleableUiTarget.empty(),
            scene_color_image: 0u64,
            scene_color_mem: 0u64,
            scene_color_view: 0u64,
            scene_depth_image: 0u64,
            scene_depth_mem: 0u64,
            scene_depth_view: 0u64,
            scene_render_pass: 0u64,
            scene_framebuffer: 0u64,
            readback_buf: WorldBufAlloc.empty(),
            world_desc_set_layout: 0u64,
            world_desc_pool: 0u64,
            world_desc_set: 0u64,
            world_pipe_layout: 0u64,
            world_pipeline: 0u64,
            world_vbuf: WorldBufAlloc.empty(),
        };

        if !fmt_q.valid || ui_width == 0u32 || ui_height == 0u32 || scene_width == 0u32 || scene_height == 0u32 {
            return ctx;
        }
        if !zui_gfx.verify_gpu_instance_abi_layout() { return ctx; }

        ctx.vk_lib = vk_dlopen("libvulkan.so.1");
        if ctx.vk_lib == c_null() { return ctx; }
        ctx.p_get_inst_proc = vk_dlsym(ctx.vk_lib, "vkGetInstanceProcAddr");
        if ctx.p_get_inst_proc == c_null() { let _ = ctx.destroy(); return ctx; }

        var r_create_instance = call_get_instance_proc_addr(ctx.p_get_inst_proc, c_null(), "vkCreateInstance");
        if r_create_instance == c_null() { let _ = ctx.destroy(); return ctx; }

        let app_name = make_cstr("zui_world_panel_3d");
        let eng_name = make_cstr("zui_w2_world3d");
        var app_info = zui_vk.VkApplicationInfo {
            s_type: 0u32,
            p_next: c_null(),
            p_application_name: app_name.as_slice()[0].^&,
            application_version: 1u32,
            p_engine_name: eng_name.as_slice()[0].^&,
            engine_version: 1u32,
            api_version: zui_vk.vk_make_api_version(1u32, 3u32, 0u32),
        };
        var ici = zui_vk.VkInstanceCreateInfo {
            s_type: 1u32,
            p_next: c_null(),
            flags: 0u32,
            p_application_info: app_info.^&,
            enabled_layer_count: 0u32, pp_enabled_layer_names: c_null(),
            enabled_extension_count: 0u32, pp_enabled_extension_names: c_null(),
        };
        var inst_rc: i32 = -1;
        trust {
            let f_ci = (r_create_instance.^&.cast.<extern "C" fn(zui_vk.VkInstanceCreateInfo^&, c_handle, c_handle~&) -> i32>()).*;
            inst_rc = f_ci(ici.^&, c_null(), ctx.instance.~&);
        }
        if inst_rc != 0 || ctx.instance == c_null() { let _ = ctx.destroy(); return ctx; }

        var r_destroy_inst = call_get_instance_proc_addr(ctx.p_get_inst_proc, ctx.instance, "vkDestroyInstance");
        if r_destroy_inst != c_null() {
            ctx.destroy_instance = Option.<extern "C" fn(c_handle, c_handle) -> ()>.Some(
                trust { (r_destroy_inst.^&.cast.<extern "C" fn(c_handle, c_handle) -> ()>()).* }
            );
        }
        ctx.p_get_dev_proc = call_get_instance_proc_addr(ctx.p_get_inst_proc, ctx.instance, "vkGetDeviceProcAddr");
        var r_enum_pd = call_get_instance_proc_addr(ctx.p_get_inst_proc, ctx.instance, "vkEnumeratePhysicalDevices");
        var r_pd_props = call_get_instance_proc_addr(ctx.p_get_inst_proc, ctx.instance, "vkGetPhysicalDeviceProperties");
        var r_pd_qfp = call_get_instance_proc_addr(ctx.p_get_inst_proc, ctx.instance, "vkGetPhysicalDeviceQueueFamilyProperties");
        var r_pd_mem = call_get_instance_proc_addr(ctx.p_get_inst_proc, ctx.instance, "vkGetPhysicalDeviceMemoryProperties");
        var r_create_dev = call_get_instance_proc_addr(ctx.p_get_inst_proc, ctx.instance, "vkCreateDevice");
        if r_enum_pd == c_null() || r_pd_props == c_null() || r_pd_qfp == c_null() || r_pd_mem == c_null() || r_create_dev == c_null() {
            let _ = ctx.destroy();
            return ctx;
        }

        var pd_count: u32 = 0u32;
        trust {
            let f_ep = (r_enum_pd.^&.cast.<extern "C" fn(c_handle, u32~&, c_handle) -> i32>()).*;
            let _ = f_ep(ctx.instance, pd_count.~&, c_null());
        }
        if pd_count == 0u32 { let _ = ctx.destroy(); return ctx; }
        if pd_count > 16u32 { pd_count = 16u32; }
        var pds: [c_handle; 16] = [c_null(); 16];
        trust {
            let f_ep2 = (r_enum_pd.^&.cast.<extern "C" fn(c_handle, u32~&, c_handle~&) -> i32>()).*;
            let _ = f_ep2(ctx.instance, pd_count.~&, pds[0].~&);
        }

        var best_idx: i64 = 0;
        var best_score: i32 = -1;
        var best_props: [u64; 103] = [0u64; 103];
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
        ctx.phys_dev = pds[best_idx];

        ctx.adapter.api_version = r_u32(best_props[0..103]^, 0);
        ctx.adapter.driver_version = r_u32(best_props[0..103]^, 4);
        ctx.adapter.vendor_id = r_u32(best_props[0..103]^, 8);
        ctx.adapter.device_id = r_u32(best_props[0..103]^, 12);
        ctx.adapter.device_type = r_u32(best_props[0..103]^, 16);
        ctx.adapter.is_hardware_gpu = ctx.adapter.device_type == 1u32 || ctx.adapter.device_type == 2u32;
        var ni: i64 = 0;
        while ni < 256 {
            let b = r_u8(best_props[0..103]^, 20 + ni);
            if b == 0u8 { break; }
            ctx.adapter.device_name.push(b);
            ni += 1;
        }

        trust {
            let f_pm = (r_pd_mem.^&.cast.<extern "C" fn(c_handle, u64~&) -> ()>()).*;
            f_pm(ctx.phys_dev, ctx.mem_props.words[0].~&);
        }

        var qf_count: u32 = 0u32;
        trust {
            let f_pq0 = (r_pd_qfp.^&.cast.<extern "C" fn(c_handle, u32~&, c_handle) -> ()>()).*;
            f_pq0(ctx.phys_dev, qf_count.~&, c_null());
        }
        if qf_count == 0u32 { let _ = ctx.destroy(); return ctx; }
        if qf_count > 16u32 { qf_count = 16u32; }
        let zero_qfp = zui_vk.VkQueueFamilyProperties {
            queue_flags: 0u32, queue_count: 0u32, timestamp_valid_bits: 0u32,
            min_image_transfer_granularity: zui_vk.VkExtent3D { width: 0u32, height: 0u32, depth: 0u32 },
        };
        var qfps: [zui_vk.VkQueueFamilyProperties; 16] = [zero_qfp; 16];
        trust {
            let f_pq1 = (r_pd_qfp.^&.cast.<extern "C" fn(c_handle, u32~&, zui_vk.VkQueueFamilyProperties~&) -> ()>()).*;
            f_pq1(ctx.phys_dev, qf_count.~&, qfps[0].~&);
        }
        var found_qf = false;
        var qi: u32 = 0u32;
        while qi < qf_count {
            let qf = qfps[i64(qi)];
            if (qf.queue_flags & 1u32) != 0u32 && qf.queue_count > 0u32 {
                ctx.queue_family = qi;
                found_qf = true;
                break;
            }
            qi += 1u32;
        }
        if !found_qf { let _ = ctx.destroy(); return ctx; }

        var prio: f32 = 1.0f32;
        var dqci = zui_vk.VkDeviceQueueCreateInfo {
            s_type: 2u32, p_next: c_null(), flags: 0u32,
            queue_family_index: ctx.queue_family, queue_count: 1u32, p_queue_priorities: prio.^&,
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
            dev_rc = f_cd(ctx.phys_dev, dci.^&, c_null(), ctx.device.~&);
        }
        if dev_rc != 0 || ctx.device == c_null() { let _ = ctx.destroy(); return ctx; }

        ctx.dt = zui_vk.VkZuiDeviceTable.load(ctx.p_get_dev_proc, ctx.device);
        ctx.hdt = zui_vk.VkHostDeviceTable.load(ctx.p_get_dev_proc, ctx.device);
        let dt = ctx.dt match { Option.Some(t) => t, Option.None() => { let _ = ctx.destroy(); return ctx; } };
        let hdt = ctx.hdt match { Option.Some(t) => t, Option.None() => { let _ = ctx.destroy(); return ctx; } };

        trust { (hdt.get_device_queue)(ctx.device, ctx.queue_family, 0u32, ctx.queue.~&); }

        var rc: i32 = -1;
        var cpci = zui_vk.VkCommandPoolCreateInfo {
            s_type: 39u32, p_next: c_null(), flags: 2u32, queue_family_index: ctx.queue_family,
        };
        trust { rc = (hdt.create_cmd_pool)(ctx.device, cpci.^&, c_null(), ctx.cmd_pool.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        var cbai = zui_vk.VkCommandBufferAllocateInfo {
            s_type: 40u32, p_next: c_null(), command_pool: ctx.cmd_pool, level: 0u32, command_buffer_count: 1u32,
        };
        trust { rc = (hdt.alloc_cmd_bufs)(ctx.device, cbai.^&, ctx.cmd_buf.~&); }
        if rc != 0 || ctx.cmd_buf == c_null() { let _ = ctx.destroy(); return ctx; }

        var fci = zui_vk.VkFenceCreateInfo { s_type: 8u32, p_next: c_null(), flags: 0u32 };
        trust { rc = (hdt.create_fence)(ctx.device, fci.^&, c_null(), ctx.fence.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        // Pass 1: Sampleable offscreen UI texture target (560x420 R8G8B8A8_SRGB, finalLayout = SHADER_READ_ONLY_OPTIMAL)
        ctx.ui_target = zui_vk.VkSampleableUiTarget.create(
            dt^, hdt^, ctx.device, ctx.mem_props^, ui_width, ui_height, color_format
        );
        if !ctx.ui_target.ready { let _ = ctx.destroy(); return ctx; }

        // Pass 2a: 3D Scene color image (768x480 R8G8B8A8_SRGB, COLOR_ATTACHMENT | TRANSFER_SRC)
        var sc_ci = zui_vk.VkImageCreateInfo {
            s_type: 14u32, p_next: c_null(), flags: 0u32,
            image_type: 1u32, format: color_format,
            extent: zui_vk.VkExtent3D { width: scene_width, height: scene_height, depth: 1u32 },
            mip_levels: 1u32, array_layers: 1u32, samples: 1u32,
            tiling: 0u32, usage: 17u32,
            sharing_mode: 0u32, queue_family_index_count: 0u32, p_queue_family_indices: c_null(),
            initial_layout: 0u32,
        };
        trust { rc = (dt.create_image)(ctx.device, sc_ci.^&, c_null(), ctx.scene_color_image.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        var sc_reqs = zui_vk.VkMemoryRequirements { size: 0u64, alignment: 0u64, memory_type_bits: 0u32 };
        trust { (dt.get_img_mem_reqs)(ctx.device, ctx.scene_color_image, sc_reqs.~&); }
        var sc_mem_idx = ctx.mem_props.find_memory_type(sc_reqs.memory_type_bits, 1u32);
        if sc_mem_idx < 0 { sc_mem_idx = ctx.mem_props.find_memory_type(sc_reqs.memory_type_bits, 0u32); }
        if sc_mem_idx < 0 { let _ = ctx.destroy(); return ctx; }
        var sc_mai = zui_vk.VkMemoryAllocateInfo {
            s_type: 5u32, p_next: c_null(), allocation_size: sc_reqs.size, memory_type_index: u32(sc_mem_idx),
        };
        trust { rc = (dt.alloc_memory)(ctx.device, sc_mai.^&, c_null(), ctx.scene_color_mem.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }
        trust { rc = (dt.bind_img_mem)(ctx.device, ctx.scene_color_image, ctx.scene_color_mem, 0u64); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        var sc_vci = zui_vk.VkImageViewCreateInfo {
            s_type: 15u32, p_next: c_null(), flags: 0u32,
            image: ctx.scene_color_image, view_type: 1u32, format: color_format,
            components: zui_vk.VkComponentMapping { r: 0u32, g: 0u32, b: 0u32, a: 0u32 },
            subresource_range: zui_vk.VkImageSubresourceRange {
                aspect_mask: 1u32, base_mip_level: 0u32, level_count: 1u32,
                base_array_layer: 0u32, layer_count: 1u32,
            },
        };
        trust { rc = (dt.create_image_view)(ctx.device, sc_vci.^&, c_null(), ctx.scene_color_view.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        // Pass 2b: Hardware D32_SFLOAT depth attachment image + view!
        var sd_ci = zui_vk.VkImageCreateInfo {
            s_type: 14u32, p_next: c_null(), flags: 0u32,
            image_type: 1u32, format: zui_vk.vk_format_d32_sfloat(),
            extent: zui_vk.VkExtent3D { width: scene_width, height: scene_height, depth: 1u32 },
            mip_levels: 1u32, array_layers: 1u32, samples: 1u32,
            tiling: 0u32, usage: 32u32, // VK_IMAGE_USAGE_DEPTH_STENCIL_ATTACHMENT_BIT
            sharing_mode: 0u32, queue_family_index_count: 0u32, p_queue_family_indices: c_null(),
            initial_layout: 0u32,
        };
        trust { rc = (dt.create_image)(ctx.device, sd_ci.^&, c_null(), ctx.scene_depth_image.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        var sd_reqs = zui_vk.VkMemoryRequirements { size: 0u64, alignment: 0u64, memory_type_bits: 0u32 };
        trust { (dt.get_img_mem_reqs)(ctx.device, ctx.scene_depth_image, sd_reqs.~&); }
        var sd_mem_idx = ctx.mem_props.find_memory_type(sd_reqs.memory_type_bits, 1u32);
        if sd_mem_idx < 0 { sd_mem_idx = ctx.mem_props.find_memory_type(sd_reqs.memory_type_bits, 0u32); }
        if sd_mem_idx < 0 { let _ = ctx.destroy(); return ctx; }
        var sd_mai = zui_vk.VkMemoryAllocateInfo {
            s_type: 5u32, p_next: c_null(), allocation_size: sd_reqs.size, memory_type_index: u32(sd_mem_idx),
        };
        trust { rc = (dt.alloc_memory)(ctx.device, sd_mai.^&, c_null(), ctx.scene_depth_mem.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }
        trust { rc = (dt.bind_img_mem)(ctx.device, ctx.scene_depth_image, ctx.scene_depth_mem, 0u64); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        var sd_vci = zui_vk.VkImageViewCreateInfo {
            s_type: 15u32, p_next: c_null(), flags: 0u32,
            image: ctx.scene_depth_image, view_type: 1u32, format: zui_vk.vk_format_d32_sfloat(),
            components: zui_vk.VkComponentMapping { r: 0u32, g: 0u32, b: 0u32, a: 0u32 },
            subresource_range: zui_vk.VkImageSubresourceRange {
                aspect_mask: 2u32, // VK_IMAGE_ASPECT_DEPTH_BIT
                base_mip_level: 0u32, level_count: 1u32,
                base_array_layer: 0u32, layer_count: 1u32,
            },
        };
        trust { rc = (dt.create_image_view)(ctx.device, sd_vci.^&, c_null(), ctx.scene_depth_view.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        // Pass 2c: 3D World RenderPass (Color attachment 0 + D32_SFLOAT depth attachment 1)
        var atts: [zui_vk.VkAttachmentDescription; 2] = [
            zui_vk.VkAttachmentDescription {
                flags: 0u32, format: color_format, samples: 1u32,
                load_op: 1u32, store_op: 0u32,
                stencil_load_op: 2u32, stencil_store_op: 1u32,
                initial_layout: 0u32, final_layout: 6u32, // TRANSFER_SRC_OPTIMAL
            },
            zui_vk.VkAttachmentDescription {
                flags: 0u32, format: zui_vk.vk_format_d32_sfloat(), samples: 1u32,
                load_op: 1u32, store_op: 1u32, // CLEAR depth to 1.0, DONT_CARE store
                stencil_load_op: 2u32, stencil_store_op: 1u32,
                initial_layout: 0u32, final_layout: 3u32, // DEPTH_STENCIL_ATTACHMENT_OPTIMAL
            },
        ];
        var col_ref = zui_vk.VkAttachmentReference { attachment: 0u32, layout: 2u32 };
        var dep_ref = zui_vk.VkAttachmentReference { attachment: 1u32, layout: 3u32 };
        var sp_desc = zui_vk.VkSubpassDescription {
            flags: 0u32, pipeline_bind_point: 0u32,
            input_attachment_count: 0u32, p_input_attachments: c_null(),
            color_attachment_count: 1u32, p_color_attachments: col_ref.^&,
            p_resolve_attachments: c_null(),
            p_depth_stencil_attachment: att_ref_ptr_to_handle(dep_ref.^&),
            preserve_attachment_count: 0u32, p_preserve_attachments: c_null(),
        };
        var sdep = zui_vk.VkSubpassDependency {
            src_subpass: 0u32, dst_subpass: 4294967295u32,
            src_stage_mask: 1024u32, dst_stage_mask: 4096u32,
            src_access_mask: 256u32, dst_access_mask: 2048u32,
            dependency_flags: 0u32,
        };
        var rpci = zui_vk.VkRenderPassCreateInfo {
            s_type: 38u32, p_next: c_null(), flags: 0u32,
            attachment_count: 2u32, p_attachments: atts[0].^&,
            subpass_count: 1u32, p_subpasses: sp_desc.^&,
            dependency_count: 1u32, p_dependencies: sdep.^&,
        };
        trust { rc = (hdt.create_render_pass)(ctx.device, rpci.^&, c_null(), ctx.scene_render_pass.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        var fb_atts: [u64; 2] = [ctx.scene_color_view, ctx.scene_depth_view];
        var fbci = zui_vk.VkFramebufferCreateInfo {
            s_type: 37u32, p_next: c_null(), flags: 0u32,
            render_pass: ctx.scene_render_pass,
            attachment_count: 2u32, p_attachments: fb_atts[0].^&,
            width: scene_width, height: scene_height, layers: 1u32,
        };
        trust { rc = (hdt.create_framebuffer)(ctx.device, fbci.^&, c_null(), ctx.scene_framebuffer.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        let rb_bytes = u64(scene_width) * u64(scene_height) * 4u64;
        ctx.readback_buf = create_host_visible_buffer(dt^, ctx.device, ctx.mem_props^, rb_bytes, 2u32);
        if ctx.readback_buf.buf == 0u64 { let _ = ctx.destroy(); return ctx; }

        // Descriptor set binding Pass 1's live `ui_target` sampler+view directly to set=0, binding=0!
        var dslb = zui_vk.VkDescriptorSetLayoutBinding {
            binding: 0u32,
            descriptor_type: 1u32, // COMBINED_IMAGE_SAMPLER
            descriptor_count: 1u32,
            stage_flags: 16u32, // FRAGMENT
            p_immutable_samplers: c_null(),
        };
        var dslci = zui_vk.VkDescriptorSetLayoutCreateInfo {
            s_type: 32u32, p_next: c_null(), flags: 0u32,
            binding_count: 1u32, p_bindings: dslb.^&,
        };
        trust { rc = (dt.create_desc_set_layout)(ctx.device, dslci.^&, c_null(), ctx.world_desc_set_layout.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        var dps = zui_vk.VkDescriptorPoolSize { desc_type: 1u32, descriptor_count: 1u32 };
        var dpci = zui_vk.VkDescriptorPoolCreateInfo {
            s_type: 33u32, p_next: c_null(), flags: 0u32,
            max_sets: 1u32, pool_size_count: 1u32, p_pool_sizes: dps.^&,
        };
        trust { rc = (dt.create_desc_pool)(ctx.device, dpci.^&, c_null(), ctx.world_desc_pool.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        var set_layouts: [u64; 1] = [ctx.world_desc_set_layout];
        var dsai = zui_vk.VkDescriptorSetAllocateInfo {
            s_type: 34u32, p_next: c_null(),
            descriptor_pool: ctx.world_desc_pool,
            descriptor_set_count: 1u32, p_set_layouts: set_layouts[0].^&,
        };
        trust { rc = (dt.alloc_desc_sets)(ctx.device, dsai.^&, ctx.world_desc_set.~&); }
        if rc != 0 { let _ = ctx.destroy(); return ctx; }

        var img_info = ctx.ui_target.descriptor_image_info();
        var wds = zui_vk.VkWriteDescriptorSet {
            s_type: 35u32, p_next: c_null(),
            dst_set: ctx.world_desc_set, dst_binding: 0u32, dst_array_element: 0u32,
            descriptor_count: 1u32, descriptor_type: 1u32,
            p_image_info: img_info.^&, p_buffer_info: c_null(), p_texel_buffer_view: c_null(),
        };
        trust { (dt.update_desc_sets)(ctx.device, 1u32, wds.^&, 0u32, c_null()); }

        let resolved_dir = zui_vk.resolve_shader_dir(shader_dir);
        if !build_world_panel_3d_pipeline(
            dt^, ctx.device, ctx.scene_render_pass, ctx.world_desc_set_layout,
            resolved_dir.as_slice(), ctx.world_pipe_layout~, ctx.world_pipeline~
        ) {
            let _ = ctx.destroy();
            return ctx;
        }

        // Populate 3D world geometry buffer (48 vertices * 48B = 2304B):
        //   [0..6]   3D floor plane (y = -1.15)
        //   [6..42]  3D foreground copper occluder pillar (6 faces = 36 verts, drawn BEFORE UI panel!)
        //   [42..48] Textured World-Space 3D UI panel quad (6 verts, drawn AFTER pillar!)
        var verts: Vec<zui_vk.WorldPanel3DVertex> = Vec.new();
        push_quad_srgb(
            verts~,
            zui_gfx.Vec3.new(-3.2, -1.15, -2.4),
            zui_gfx.Vec3.new(3.2, -1.15, -2.4),
            zui_gfx.Vec3.new(3.2, -1.15, 2.2),
            zui_gfx.Vec3.new(-3.2, -1.15, 2.2),
            24u8, 44u8, 56u8
        );
        push_aabb_mesh(verts~, occluder);
        push_textured_panel_quad(verts~, panel);

        let vsl = verts.as_slice();
        let vbytes = u64(vsl.len()) * 48u64;
        ctx.world_vbuf = create_host_visible_buffer(dt^, ctx.device, ctx.mem_props^, vbytes, 128u32);
        if ctx.world_vbuf.buf == 0u64 { let _ = ctx.destroy(); return ctx; }
        trust {
            let _ = memcpy(ctx.world_vbuf.mapped, (vsl[0].^&).cast.<u8>(), usize(vbytes));
        }

        ctx.ready = true;
        return ctx;
    }

    pub fn create_borrowed_zui_renderer(self~, shader_dir: [u8]^) -> zui_vk.ZuiVulkanRenderer {
        let rid = self.next_renderer_id;
        self.next_renderer_id = self.next_renderer_id +% 1u64;
        if self.next_renderer_id == 0u64 { self.next_renderer_id = 1u64; }
        return zui_vk.ZuiVulkanRenderer.init_borrowed_with_id(
            self.p_get_dev_proc,
            self.device,
            self.mem_props,
            self.ui_target.render_pass,
            self.color_format,
            shader_dir,
            rid
        );
    }

    pub fn cmd_buf_handle(self^) -> c_handle {
        return self.cmd_buf;
    }

    pub fn begin_frame_cmd(self~) -> bool {
        if !self.ready { return false; }
        let hdt = self.hdt match { Option.Some(t) => t, Option.None() => { return false; } };
        var rc: i32 = -1;
        trust { rc = (hdt.reset_cmd_buf)(self.cmd_buf, 0u32); }
        if rc != 0 { return false; }
        var cbbi = zui_vk.VkCommandBufferBeginInfo {
            s_type: 42u32, p_next: c_null(), flags: 1u32, p_inheritance_info: c_null(),
        };
        trust { rc = (hdt.begin_cmd_buf)(self.cmd_buf, cbbi.^&); }
        return rc == 0;
    }

    // Pass 1: Begin rendering live ZUI SettingsWorkbench into the sampleable 560x420 sRGB texture.
    pub fn begin_ui_texture_pass(self^) {
        let hdt = self.hdt match { Option.Some(t) => t, Option.None() => { return; } };
        let bg_r = zui_abi.srgb_u8_to_linear(21u8);
        let bg_g = zui_abi.srgb_u8_to_linear(27u8);
        let bg_b = zui_abi.srgb_u8_to_linear(36u8);
        self.ui_target.begin_render_pass(hdt^, self.cmd_buf, bg_r, bg_g, bg_b, 1.0f32);
    }

    pub fn end_render_pass(self^) {
        let hdt = self.hdt match { Option.Some(t) => t, Option.None() => { return; } };
        trust { (hdt.cmd_end_render_pass)(self.cmd_buf); }
    }

    // Pass 2: Open 3D perspective render pass (color + D32_SFLOAT depth cleared to 1.0)
    // and draw floor -> foreground copper occluder pillar -> textured world-space UI panel!
    pub fn render_3d_world_pass(self^, view_proj: zui_gfx.Mat4) {
        let dt = self.dt match { Option.Some(t) => t, Option.None() => { return; } };
        let hdt = self.hdt match { Option.Some(t) => t, Option.None() => { return; } };

        // Clear color: twilight navy sRGB(14, 20, 36); clear depth: 1.0f32
        var clear_vals: [f32; 8] = [
            zui_abi.srgb_u8_to_linear(14u8),
            zui_abi.srgb_u8_to_linear(20u8),
            zui_abi.srgb_u8_to_linear(36u8),
            1.0f32,
            1.0f32,
            0.0f32,
            0.0f32,
            0.0f32,
        ];
        var rpbi = zui_vk.VkRenderPassBeginInfo {
            s_type: 43u32,
            p_next: c_null(),
            render_pass: self.scene_render_pass,
            framebuffer: self.scene_framebuffer,
            render_area: zui_vk.VkRect2D {
                offset: zui_vk.VkOffset2D { x: 0, y: 0 },
                extent: zui_vk.VkExtent2D { width: self.scene_width, height: self.scene_height },
            },
            clear_value_count: 2u32,
            p_clear_values: clear_vals[0].^&,
        };

        var vp = zui_vk.VkViewport {
            x: 0.0f32, y: 0.0f32,
            width: f32(self.scene_width), height: f32(self.scene_height),
            min_depth: 0.0f32, max_depth: 1.0f32,
        };
        var sc = zui_vk.VkRect2D {
            offset: zui_vk.VkOffset2D { x: 0, y: 0 },
            extent: zui_vk.VkExtent2D { width: self.scene_width, height: self.scene_height },
        };

        let mvp_arr = view_proj.to_f32_array();
        var pc_solid: [f32; 20] = [0.0f32; 20];
        var pc_tex: [f32; 20] = [0.0f32; 20];
        var i: i64 = 0;
        while i < 16 {
            pc_solid[i] = mvp_arr[i];
            pc_tex[i] = mvp_arr[i];
            i += 1;
        }
        pc_solid[16] = 0.0f32; // Mode B: solid 3D geometry
        pc_tex[16] = 1.0f32;   // Mode A: sample Pass 1 live UI texture

        var vbuf: u64 = self.world_vbuf.buf;
        var zero_off: u64 = 0u64;
        var dset: u64 = self.world_desc_set;

        trust {
            (hdt.cmd_begin_render_pass)(self.cmd_buf, rpbi.^&, 0u32);
            (dt.cmd_set_viewport)(self.cmd_buf, 0u32, 1u32, vp.^&);
            (dt.cmd_set_scissor)(self.cmd_buf, 0u32, 1u32, sc.^&);
            (dt.cmd_bind_pipeline)(self.cmd_buf, 0u32, self.world_pipeline);
            (dt.cmd_bind_desc_sets)(self.cmd_buf, 0u32, self.world_pipe_layout, 0u32, 1u32, dset.^&, 0u32, c_null());
            (dt.cmd_bind_vertex_bufs)(self.cmd_buf, 0u32, 1u32, vbuf.^&, zero_off.^&);

            // 1. Draw 3D floor (0..6) and foreground copper occluder pillar (6..42) FIRST!
            (dt.cmd_push_constants)(self.cmd_buf, self.world_pipe_layout, 17u32, 0u32, 80u32, f32_ptr_to_handle(pc_solid[0].^&));
            (dt.cmd_draw)(self.cmd_buf, 42u32, 1u32, 0u32, 0u32);

            // 2. Draw angled textured World-Space 3D UI panel quad (42..48) SECOND!
            //    Hardware D32_SFLOAT depth test (VK_COMPARE_OP_LESS) MUST reject fragments behind the pillar!
            (dt.cmd_push_constants)(self.cmd_buf, self.world_pipe_layout, 17u32, 0u32, 80u32, f32_ptr_to_handle(pc_tex[0].^&));
            (dt.cmd_draw)(self.cmd_buf, 6u32, 1u32, 42u32, 0u32);

            (hdt.cmd_end_render_pass)(self.cmd_buf);
        }
    }

    pub fn copy_submit_and_wait(self~, zui: zui_vk.ZuiVulkanRenderer~, lease: zui_vk.GpuFrameLease) -> bool {
        let hdt = self.hdt match {
            Option.Some(t) => t,
            Option.None() => { let _ = zui.on_submit_failed(lease); return false; }
        };
        var region = zui_vk.VkBufferImageCopy {
            buffer_offset: 0u64,
            buffer_row_length: 0u32,
            buffer_image_height: 0u32,
            image_subresource: zui_vk.VkImageSubresourceLayers {
                aspect_mask: 1u32, mip_level: 0u32, base_array_layer: 0u32, layer_count: 1u32,
            },
            image_offset: zui_vk.VkOffset3D { x: 0, y: 0, z: 0 },
            image_extent: zui_vk.VkExtent3D { width: self.scene_width, height: self.scene_height, depth: 1u32 },
        };
        var rc: i32 = -1;
        trust {
            (hdt.cmd_copy_img_to_buf)(self.cmd_buf, self.scene_color_image, 6u32, self.readback_buf.buf, 1u32, region.^&);
            rc = (hdt.end_cmd_buf)(self.cmd_buf);
        }
        if rc != 0 {
            let _ = zui.on_submit_failed(lease);
            return false;
        }
        var fen: u64 = self.fence;
        trust { rc = (hdt.reset_fences)(self.device, 1u32, fen.^&); }
        if rc != 0 {
            let _ = zui.on_submit_failed(lease);
            return false;
        }
        var cb_arr: [c_handle; 1] = [self.cmd_buf];
        var si = zui_vk.VkSubmitInfo {
            s_type: 4u32, p_next: c_null(),
            wait_semaphore_count: 0u32, p_wait_semaphores: c_null(), p_wait_dst_stage_mask: c_null(),
            command_buffer_count: 1u32, p_command_buffers: cb_arr[0].^&,
            signal_semaphore_count: 0u32, p_signal_semaphores: c_null(),
        };
        trust { rc = (hdt.queue_submit)(self.queue, 1u32, si.^&, self.fence); }
        if rc != 0 {
            let _ = zui.on_submit_failed(lease);
            return false;
        }
        self.host_queue_submits += 1u64;

        if !zui.mark_frame_submitted(lease) {
            trust { let _ = (hdt.device_wait_idle)(self.device); }
            return false;
        }
        trust { rc = (hdt.wait_for_fences)(self.device, 1u32, fen.^&, 1u32, 10000000000u64); }
        if rc != 0 {
            trust { let _ = (hdt.device_wait_idle)(self.device); }
            zui.mark_device_wait_failed();
            return false;
        }
        return zui.on_host_fence_completed(lease);
    }

    pub fn readback_scene_rgba(self^) -> Vec<u8> {
        let total = i64(self.scene_width) * i64(self.scene_height) * 4;
        return copy_mapped_to_vec(self.readback_buf.mapped, total);
    }

    pub fn wait_device_idle(self^) -> bool {
        if self.device == c_null() { return false; }
        let hdt = self.hdt match { Option.Some(t) => t, Option.None() => { return false; } };
        var rc: i32 = -1;
        trust { rc = (hdt.device_wait_idle)(self.device); }
        return rc == 0;
    }

    pub fn destroy(self~) -> bool {
        if self.device != c_null() {
            if !self.wait_device_idle() {
                self.ready = false;
                return false;
            }
            self.dt match {
                Option.Some(dt) => {
                    self.hdt match {
                        Option.Some(hdt) => {
                            self.ui_target.destroy(dt^, hdt^, self.device);
                        }
                        Option.None() => {}
                    };
                    destroy_buffer_alloc(dt^, self.device, self.world_vbuf~);
                    destroy_buffer_alloc(dt^, self.device, self.readback_buf~);
                    trust {
                        if self.world_pipeline != 0u64 { (dt.destroy_pipeline)(self.device, self.world_pipeline, c_null()); }
                        if self.world_pipe_layout != 0u64 { (dt.destroy_pipeline_layout)(self.device, self.world_pipe_layout, c_null()); }
                        if self.world_desc_pool != 0u64 { (dt.destroy_desc_pool)(self.device, self.world_desc_pool, c_null()); }
                        if self.world_desc_set_layout != 0u64 { (dt.destroy_desc_set_layout)(self.device, self.world_desc_set_layout, c_null()); }
                        if self.scene_depth_view != 0u64 { (dt.destroy_image_view)(self.device, self.scene_depth_view, c_null()); }
                        if self.scene_depth_image != 0u64 { (dt.destroy_image)(self.device, self.scene_depth_image, c_null()); }
                        if self.scene_depth_mem != 0u64 { (dt.free_memory)(self.device, self.scene_depth_mem, c_null()); }
                        if self.scene_color_view != 0u64 { (dt.destroy_image_view)(self.device, self.scene_color_view, c_null()); }
                        if self.scene_color_image != 0u64 { (dt.destroy_image)(self.device, self.scene_color_image, c_null()); }
                        if self.scene_color_mem != 0u64 { (dt.free_memory)(self.device, self.scene_color_mem, c_null()); }
                    }
                }
                Option.None() => {}
            };
            self.world_pipeline = 0u64;
            self.world_pipe_layout = 0u64;
            self.world_desc_pool = 0u64;
            self.world_desc_set_layout = 0u64;
            self.scene_depth_view = 0u64;
            self.scene_depth_image = 0u64;
            self.scene_depth_mem = 0u64;
            self.scene_color_view = 0u64;
            self.scene_color_image = 0u64;
            self.scene_color_mem = 0u64;

            self.hdt match {
                Option.Some(hdt) => {
                    trust {
                        if self.scene_framebuffer != 0u64 { (hdt.destroy_framebuffer)(self.device, self.scene_framebuffer, c_null()); }
                        if self.scene_render_pass != 0u64 { (hdt.destroy_render_pass)(self.device, self.scene_render_pass, c_null()); }
                        if self.fence != 0u64 { (hdt.destroy_fence)(self.device, self.fence, c_null()); }
                        if self.cmd_pool != 0u64 { (hdt.destroy_cmd_pool)(self.device, self.cmd_pool, c_null()); }
                        (hdt.destroy_device)(self.device, c_null());
                    }
                }
                Option.None() => {}
            };
            self.scene_framebuffer = 0u64;
            self.scene_render_pass = 0u64;
            self.fence = 0u64;
            self.cmd_pool = 0u64;
            self.device = c_null();
        }
        if self.instance != c_null() {
            self.destroy_instance match {
                Option.Some(f_di) => { trust { f_di(self.instance, c_null()); } }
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
