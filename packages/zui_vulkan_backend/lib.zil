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

fn u64_ptr_to_handle(p: u64^&) -> c_handle {
    var x = p;
    trust {
        return (x.^&.cast.<c_handle>()).*;
    }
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

fn copy_bytes_to_mapped(dst_mapped: c_handle, byte_off: usize, src: [u8]^) {
    if src.len() == 0 || dst_mapped == c_null() { return; }
    let dst_u64 = c_handle_to_u64(dst_mapped) +% u64(byte_off);
    let dst_h = u64_to_c_handle(dst_u64);
    trust {
        let _ = memcpy(dst_h, src[0].^&, usize(src.len()));
    }
}

// Single direct bulk `memcpy` of #[align(16)] 64B `GpuRectInstanceV1` slice from
// `gpu_batches.rect_instances` into mapped Vulkan vertex memory (0 intermediate byte-packing loop,
// 0 temp `Vec<u8>`). Rejects out-of-bounds writes before touching mapped memory.
// Caller MUST have verified `zui_gfx.verify_gpu_instance_abi_layout()` first!
fn copy_rects_to_mapped(dst_mapped: c_handle, dst_size_bytes: u64, rects: [zui_gfx.GpuRectInstanceV1]^) -> bool {
    if rects.len() == 0 { return true; }
    if dst_mapped == c_null() { return false; }
    let max_rects = dst_size_bytes / 64u64;
    if u64(rects.len()) > max_rects {
        return false;
    }
    trust {
        let src_bytes = (rects[0].^&).cast.<u8>();
        let _ = memcpy(dst_mapped, src_bytes, usize(rects.len()) * 64usize);
    }
    return true;
}

// Direct typed struct write of a single #[align(16)] 64B `GpuGlyphInstanceV1` straight into
// mapped Vulkan vertex memory at checked byte offset `index * 64` (0 transient `Vec<GpuGlyphInstanceV1>`,
// 0 temp `Vec<u8>`). Rejects negative or out-of-bounds indices before touching mapped memory.
// Caller MUST have verified `zui_gfx.verify_gpu_instance_abi_layout()` first!
fn write_glyph_to_mapped_at(
    dst_mapped: c_handle,
    dst_size_bytes: u64,
    index: i64,
    glyph: zui_gfx.GpuGlyphInstanceV1
) -> bool {
    if dst_mapped == c_null() || index < 0 {
        return false;
    }
    let idx_u = u64(index);
    let max_glyphs = dst_size_bytes / 64u64;
    if idx_u >= max_glyphs {
        return false;
    }
    var g = glyph;
    let byte_off = idx_u * 64u64;
    let dst_h = u64_to_c_handle(c_handle_to_u64(dst_mapped) +% byte_off);
    trust {
        let src_bytes = (g.^&).cast.<u8>();
        let _ = memcpy(dst_h, src_bytes, 64usize);
    }
    return true;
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

// ============================================================================
// Part 2: Verified Vulkan 1.3 Constants & Strongly-Typed Pointer-Passed C Structs
//   All structs below match Linux x86_64 `<vulkan/vulkan_core.h>` C11 layout
//   (passed ONLY by `T^&` / `T~&` pointer across C ABI; zero ZIL enums inside!).
// ============================================================================

pub fn vk_format_r8_unorm() -> u32 { return 9u32; }
pub fn vk_format_r8g8b8a8_unorm() -> u32 { return 37u32; }
pub fn vk_format_r8g8b8a8_srgb() -> u32 { return 43u32; }
pub fn vk_format_b8g8r8a8_unorm() -> u32 { return 44u32; }
pub fn vk_format_b8g8r8a8_srgb() -> u32 { return 50u32; }
pub fn vk_format_r16g16b16a16_sfloat() -> u32 { return 97u32; }
pub fn vk_format_r32_uint() -> u32 { return 98u32; }
pub fn vk_format_r32_sfloat() -> u32 { return 100u32; }
pub fn vk_format_r32g32_sfloat() -> u32 { return 103u32; }
pub fn vk_format_r32g32b32_sfloat() -> u32 { return 106u32; }
pub fn vk_format_r32g32b32a32_sfloat() -> u32 { return 109u32; }
pub fn vk_format_d32_sfloat() -> u32 { return 126u32; }

// Explicit render-target color encoding ownership (v0.6.2 §5.4):
//   - `Srgb8` (e.g. VK_FORMAT_R8G8B8A8_SRGB = 43, VK_FORMAT_B8G8R8A8_SRGB = 50): GPU decodes dst
//     sRGB->linear for linear-light blending and encodes linear->sRGB on write with full 8-bit
//     dark-tone precision. Display export preserves sRGB values WITHOUT double-encoding.
//   - `LinearUnorm8` (e.g. VK_FORMAT_R8G8B8A8_UNORM = 37, VK_FORMAT_B8G8R8A8_UNORM = 44): borrowed
//     linear target; raw readback preserves linear bytes for numeric checks, and display export
//     applies IEC 61966-2-1 linear->sRGB ONCE.
pub enum TargetColorEncoding {
    Srgb8,
    LinearUnorm8,
}

pub fn target_color_encoding_eq(a: TargetColorEncoding, b: TargetColorEncoding) -> bool {
    let ta = a match {
        TargetColorEncoding.Srgb8 => 1u32,
        TargetColorEncoding.LinearUnorm8 => 2u32,
    };
    let tb = b match {
        TargetColorEncoding.Srgb8 => 1u32,
        TargetColorEncoding.LinearUnorm8 => 2u32,
    };
    return ta == tb;
}

// Explicit render-target memory channel order for 4-byte offscreen color targets:
//   - `Rgba`: byte order [R, G, B, A] (VK_FORMAT_R8G8B8A8_UNORM = 37, VK_FORMAT_R8G8B8A8_SRGB = 43)
//   - `Bgra`: byte order [B, G, R, A] (VK_FORMAT_B8G8R8A8_UNORM = 44, VK_FORMAT_B8G8R8A8_SRGB = 50)
pub enum TargetChannelOrder {
    Rgba,
    Bgra,
}

pub fn target_channel_order_eq(a: TargetChannelOrder, b: TargetChannelOrder) -> bool {
    let ta = a match {
        TargetChannelOrder.Rgba => 1u32,
        TargetChannelOrder.Bgra => 2u32,
    };
    let tb = b match {
        TargetChannelOrder.Rgba => 1u32,
        TargetChannelOrder.Bgra => 2u32,
    };
    return ta == tb;
}

pub struct OffscreenColorFormatInfo {
    pub supported: bool,
    pub bytes_per_pixel: u32,
    pub encoding: TargetColorEncoding,
    pub channel_order: TargetChannelOrder,
}

pub struct VkFormatQueryResult {
    pub valid: bool,
    pub bytes_per_pixel: u32,
    pub encoding: TargetColorEncoding,
    pub channel_order: TargetChannelOrder,
}

// Authoritative offscreen color format metadata & validation table.
// Strictly accepts the 4 supported 4-byte formats (37/43/44/50) and rejects all other formats
// (including 8B/px R16G16B16A16_SFLOAT = 97 or unknown IDs) BEFORE any Vulkan resources are allocated.
pub fn inspect_offscreen_color_format(vk_format: u32) -> OffscreenColorFormatInfo {
    if vk_format == vk_format_r8g8b8a8_unorm() {
        return OffscreenColorFormatInfo {
            supported: true,
            bytes_per_pixel: 4u32,
            encoding: TargetColorEncoding.LinearUnorm8,
            channel_order: TargetChannelOrder.Rgba,
        };
    }
    if vk_format == vk_format_r8g8b8a8_srgb() {
        return OffscreenColorFormatInfo {
            supported: true,
            bytes_per_pixel: 4u32,
            encoding: TargetColorEncoding.Srgb8,
            channel_order: TargetChannelOrder.Rgba,
        };
    }
    if vk_format == vk_format_b8g8r8a8_unorm() {
        return OffscreenColorFormatInfo {
            supported: true,
            bytes_per_pixel: 4u32,
            encoding: TargetColorEncoding.LinearUnorm8,
            channel_order: TargetChannelOrder.Bgra,
        };
    }
    if vk_format == vk_format_b8g8r8a8_srgb() {
        return OffscreenColorFormatInfo {
            supported: true,
            bytes_per_pixel: 4u32,
            encoding: TargetColorEncoding.Srgb8,
            channel_order: TargetChannelOrder.Bgra,
        };
    }
    return OffscreenColorFormatInfo {
        supported: false,
        bytes_per_pixel: 0u32,
        encoding: TargetColorEncoding.LinearUnorm8,
        channel_order: TargetChannelOrder.Rgba,
    };
}

pub fn query_offscreen_color_format(fmt: u32) -> VkFormatQueryResult {
    let info = inspect_offscreen_color_format(fmt);
    return VkFormatQueryResult {
        valid: info.supported,
        bytes_per_pixel: info.bytes_per_pixel,
        encoding: info.encoding,
        channel_order: info.channel_order,
    };
}

pub fn try_inspect_offscreen_color_format(fmt: u32) -> Option<OffscreenColorFormatInfo> {
    let info = inspect_offscreen_color_format(fmt);
    if !info.supported {
        return Option.<OffscreenColorFormatInfo>.None();
    }
    return Option.<OffscreenColorFormatInfo>.Some(info);
}

pub fn try_encoding_from_vk_format(fmt: u32) -> Option<TargetColorEncoding> {
    let info = inspect_offscreen_color_format(fmt);
    if !info.supported {
        return Option.<TargetColorEncoding>.None();
    }
    return Option.<TargetColorEncoding>.Some(info.encoding);
}

pub fn try_channel_order_from_vk_format(fmt: u32) -> Option<TargetChannelOrder> {
    let info = inspect_offscreen_color_format(fmt);
    if !info.supported {
        return Option.<TargetChannelOrder>.None();
    }
    return Option.<TargetChannelOrder>.Some(info.channel_order);
}

// Legacy convenience getters (callers handling untrusted/external VkFormats MUST prefer
// `try_encoding_from_vk_format` / `try_channel_order_from_vk_format` / `query_offscreen_color_format`).
pub fn encoding_from_vk_format(fmt: u32) -> TargetColorEncoding {
    return try_encoding_from_vk_format(fmt) match {
        Option.Some(enc) => enc,
        Option.None() => TargetColorEncoding.LinearUnorm8,
    };
}

pub fn channel_order_from_vk_format(fmt: u32) -> TargetChannelOrder {
    return try_channel_order_from_vk_format(fmt) match {
        Option.Some(ord) => ord,
        Option.None() => TargetChannelOrder.Rgba,
    };
}

pub fn vk_format_label(fmt: u32) -> [u8]^ {
    if fmt == vk_format_r8g8b8a8_srgb() {
        return "VK_FORMAT_R8G8B8A8_SRGB (43)";
    }
    if fmt == vk_format_r8g8b8a8_unorm() {
        return "VK_FORMAT_R8G8B8A8_UNORM (37)";
    }
    if fmt == vk_format_b8g8r8a8_srgb() {
        return "VK_FORMAT_B8G8R8A8_SRGB (50)";
    }
    if fmt == vk_format_b8g8r8a8_unorm() {
        return "VK_FORMAT_B8G8R8A8_UNORM (44)";
    }
    return "VK_FORMAT_UNKNOWN";
}

pub fn linear_unorm8_to_srgb8_channel(v: u8) -> u8 {
    return zui_abi.linear_to_srgb_u8(f32(f64(v) / 255.0));
}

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

pub struct VkViewport {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub min_depth: f32,
    pub max_depth: f32,
}

pub struct VkOffset2D {
    pub x: i32,
    pub y: i32,
}

pub struct VkExtent2D {
    pub width: u32,
    pub height: u32,
}

pub struct VkRect2D {
    pub offset: VkOffset2D,
    pub extent: VkExtent2D,
}

pub struct VkOffset3D {
    pub x: i32,
    pub y: i32,
    pub z: i32,
}

pub struct VkExtent3D {
    pub width: u32,
    pub height: u32,
    pub depth: u32,
}

pub struct VkPushConstantRange {
    pub stage_flags: u32,
    pub offset: u32,
    pub size: u32,
}

pub struct VkMemoryRequirements {
    pub size: u64,
    pub alignment: u64,
    pub memory_type_bits: u32,
}

pub struct VkBufferCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub size: u64,
    pub usage: u32,
    pub sharing_mode: u32,
    pub queue_family_index_count: u32,
    pub p_queue_family_indices: c_handle,
}

pub struct VkMemoryAllocateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub allocation_size: u64,
    pub memory_type_index: u32,
}

pub struct VkShaderModuleCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub code_size: usize,
    pub p_code: u32^&,
}

pub struct VkPipelineLayoutCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub set_layout_count: u32,
    pub p_set_layouts: c_handle,
    pub push_constant_range_count: u32,
    pub p_push_constant_ranges: VkPushConstantRange^&,
}

pub struct VkDescriptorSetLayoutBinding {
    pub binding: u32,
    pub descriptor_type: u32,
    pub descriptor_count: u32,
    pub stage_flags: u32,
    pub p_immutable_samplers: c_handle,
}

pub struct VkDescriptorSetLayoutCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub binding_count: u32,
    pub p_bindings: VkDescriptorSetLayoutBinding^&,
}

pub struct VkDescriptorPoolSize {
    pub desc_type: u32,
    pub descriptor_count: u32,
}

pub struct VkDescriptorPoolCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub max_sets: u32,
    pub pool_size_count: u32,
    pub p_pool_sizes: VkDescriptorPoolSize^&,
}

pub struct VkDescriptorSetAllocateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub descriptor_pool: u64,
    pub descriptor_set_count: u32,
    pub p_set_layouts: u64^&,
}

pub struct VkDescriptorImageInfo {
    pub sampler: u64,
    pub image_view: u64,
    pub image_layout: u32,
}

pub struct VkWriteDescriptorSet {
    pub s_type: u32,
    pub p_next: c_handle,
    pub dst_set: u64,
    pub dst_binding: u32,
    pub dst_array_element: u32,
    pub descriptor_count: u32,
    pub descriptor_type: u32,
    pub p_image_info: VkDescriptorImageInfo^&,
    pub p_buffer_info: c_handle,
    pub p_texel_buffer_view: c_handle,
}

pub struct VkComponentMapping {
    pub r: u32,
    pub g: u32,
    pub b: u32,
    pub a: u32,
}

pub struct VkImageSubresourceRange {
    pub aspect_mask: u32,
    pub base_mip_level: u32,
    pub level_count: u32,
    pub base_array_layer: u32,
    pub layer_count: u32,
}

pub struct VkImageSubresourceLayers {
    pub aspect_mask: u32,
    pub mip_level: u32,
    pub base_array_layer: u32,
    pub layer_count: u32,
}

pub struct VkImageCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub image_type: u32,
    pub format: u32,
    pub extent: VkExtent3D,
    pub mip_levels: u32,
    pub array_layers: u32,
    pub samples: u32,
    pub tiling: u32,
    pub usage: u32,
    pub sharing_mode: u32,
    pub queue_family_index_count: u32,
    pub p_queue_family_indices: c_handle,
    pub initial_layout: u32,
}

pub struct VkImageViewCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub image: u64,
    pub view_type: u32,
    pub format: u32,
    pub components: VkComponentMapping,
    pub subresource_range: VkImageSubresourceRange,
}

pub struct VkSamplerCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub mag_filter: u32,
    pub min_filter: u32,
    pub mipmap_mode: u32,
    pub address_mode_u: u32,
    pub address_mode_v: u32,
    pub address_mode_w: u32,
    pub mip_lod_bias: f32,
    pub anisotropy_enable: u32,
    pub max_anisotropy: f32,
    pub compare_enable: u32,
    pub compare_op: u32,
    pub min_lod: f32,
    pub max_lod: f32,
    pub border_color: u32,
    pub unnormalized_coordinates: u32,
}

pub struct VkImageMemoryBarrier {
    pub s_type: u32,
    pub p_next: c_handle,
    pub src_access_mask: u32,
    pub dst_access_mask: u32,
    pub old_layout: u32,
    pub new_layout: u32,
    pub src_queue_family_index: u32,
    pub dst_queue_family_index: u32,
    pub image: u64,
    pub subresource_range: VkImageSubresourceRange,
}

pub struct VkBufferImageCopy {
    pub buffer_offset: u64,
    pub buffer_row_length: u32,
    pub buffer_image_height: u32,
    pub image_subresource: VkImageSubresourceLayers,
    pub image_offset: VkOffset3D,
    pub image_extent: VkExtent3D,
}

pub struct VkPipelineShaderStageCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub stage: u32,
    pub module: u64,
    pub p_name: u8^&,
    pub p_specialization_info: c_handle,
}

pub struct VkVertexInputBindingDescription {
    pub binding: u32,
    pub stride: u32,
    pub input_rate: u32,
}

pub struct VkVertexInputAttributeDescription {
    pub location: u32,
    pub binding: u32,
    pub format: u32,
    pub offset: u32,
}

pub struct VkPipelineVertexInputStateCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub vertex_binding_description_count: u32,
    pub p_vertex_binding_descriptions: VkVertexInputBindingDescription^&,
    pub vertex_attribute_description_count: u32,
    pub p_vertex_attribute_descriptions: VkVertexInputAttributeDescription^&,
}

pub struct VkPipelineInputAssemblyStateCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub topology: u32,
    pub primitive_restart_enable: u32,
}

pub struct VkPipelineViewportStateCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub viewport_count: u32,
    pub p_viewports: c_handle,
    pub scissor_count: u32,
    pub p_scissors: c_handle,
}

pub struct VkPipelineRasterizationStateCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub depth_clamp_enable: u32,
    pub rasterizer_discard_enable: u32,
    pub polygon_mode: u32,
    pub cull_mode: u32,
    pub front_face: u32,
    pub depth_bias_enable: u32,
    pub depth_bias_constant_factor: f32,
    pub depth_bias_clamp: f32,
    pub depth_bias_slope_factor: f32,
    pub line_width: f32,
}

pub struct VkPipelineMultisampleStateCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub rasterization_samples: u32,
    pub sample_shading_enable: u32,
    pub min_sample_shading: f32,
    pub p_sample_mask: c_handle,
    pub alpha_to_coverage_enable: u32,
    pub alpha_to_one_enable: u32,
}

pub struct VkPipelineColorBlendAttachmentState {
    pub blend_enable: u32,
    pub src_color_blend_factor: u32,
    pub dst_color_blend_factor: u32,
    pub color_blend_op: u32,
    pub src_alpha_blend_factor: u32,
    pub dst_alpha_blend_factor: u32,
    pub alpha_blend_op: u32,
    pub color_write_mask: u32,
}

pub struct VkPipelineColorBlendStateCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub logic_op_enable: u32,
    pub logic_op: u32,
    pub attachment_count: u32,
    pub p_attachments: VkPipelineColorBlendAttachmentState^&,
    pub blend_constants: [f32; 4],
}

pub struct VkPipelineDynamicStateCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub dynamic_state_count: u32,
    pub p_dynamic_states: u32^&,
}

pub struct VkGraphicsPipelineCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub stage_count: u32,
    pub p_stages: VkPipelineShaderStageCreateInfo^&,
    pub p_vertex_input_state: VkPipelineVertexInputStateCreateInfo^&,
    pub p_input_assembly_state: VkPipelineInputAssemblyStateCreateInfo^&,
    pub p_tessellation_state: c_handle,
    pub p_viewport_state: VkPipelineViewportStateCreateInfo^&,
    pub p_rasterization_state: VkPipelineRasterizationStateCreateInfo^&,
    pub p_multisample_state: VkPipelineMultisampleStateCreateInfo^&,
    pub p_depth_stencil_state: c_handle,
    pub p_color_blend_state: VkPipelineColorBlendStateCreateInfo^&,
    pub p_dynamic_state: VkPipelineDynamicStateCreateInfo^&,
    pub layout: u64,
    pub render_pass: u64,
    pub subpass: u32,
    pub base_pipeline_handle: u64,
    pub base_pipeline_index: i32,
}

struct ZuiPushConstants {
    viewport_w: f32,
    viewport_h: f32,
    _pad0: f32,
    _pad1: f32,
}

pub struct VkApplicationInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub p_application_name: u8^&,
    pub application_version: u32,
    pub p_engine_name: u8^&,
    pub engine_version: u32,
    pub api_version: u32,
}

pub struct VkInstanceCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub p_application_info: VkApplicationInfo^&,
    pub enabled_layer_count: u32,
    pub pp_enabled_layer_names: c_handle,
    pub enabled_extension_count: u32,
    pub pp_enabled_extension_names: c_handle,
}

pub struct VkQueueFamilyProperties {
    pub queue_flags: u32,
    pub queue_count: u32,
    pub timestamp_valid_bits: u32,
    pub min_image_transfer_granularity: VkExtent3D,
}

pub struct VkDeviceQueueCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub queue_family_index: u32,
    pub queue_count: u32,
    pub p_queue_priorities: f32^&,
}

pub struct VkDeviceCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub queue_create_info_count: u32,
    pub p_queue_create_infos: VkDeviceQueueCreateInfo^&,
    pub enabled_layer_count: u32,
    pub pp_enabled_layer_names: c_handle,
    pub enabled_extension_count: u32,
    pub pp_enabled_extension_names: c_handle,
    pub p_enabled_features: c_handle,
}

pub struct VkCommandPoolCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub queue_family_index: u32,
}

pub struct VkCommandBufferAllocateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub command_pool: u64,
    pub level: u32,
    pub command_buffer_count: u32,
}

pub struct VkFenceCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
}

pub struct VkAttachmentDescription {
    pub flags: u32,
    pub format: u32,
    pub samples: u32,
    pub load_op: u32,
    pub store_op: u32,
    pub stencil_load_op: u32,
    pub stencil_store_op: u32,
    pub initial_layout: u32,
    pub final_layout: u32,
}

pub struct VkAttachmentReference {
    pub attachment: u32,
    pub layout: u32,
}

pub struct VkSubpassDescription {
    pub flags: u32,
    pub pipeline_bind_point: u32,
    pub input_attachment_count: u32,
    pub p_input_attachments: c_handle,
    pub color_attachment_count: u32,
    pub p_color_attachments: VkAttachmentReference^&,
    pub p_resolve_attachments: c_handle,
    pub p_depth_stencil_attachment: c_handle,
    pub preserve_attachment_count: u32,
    pub p_preserve_attachments: c_handle,
}

pub struct VkSubpassDependency {
    pub src_subpass: u32,
    pub dst_subpass: u32,
    pub src_stage_mask: u32,
    pub dst_stage_mask: u32,
    pub src_access_mask: u32,
    pub dst_access_mask: u32,
    pub dependency_flags: u32,
}

pub struct VkRenderPassCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub attachment_count: u32,
    pub p_attachments: VkAttachmentDescription^&,
    pub subpass_count: u32,
    pub p_subpasses: VkSubpassDescription^&,
    pub dependency_count: u32,
    pub p_dependencies: VkSubpassDependency^&,
}

pub struct VkFramebufferCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub render_pass: u64,
    pub attachment_count: u32,
    pub p_attachments: u64^&,
    pub width: u32,
    pub height: u32,
    pub layers: u32,
}

pub struct VkCommandBufferBeginInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub p_inheritance_info: c_handle,
}

pub struct VkRenderPassBeginInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub render_pass: u64,
    pub framebuffer: u64,
    pub render_area: VkRect2D,
    pub clear_value_count: u32,
    pub p_clear_values: f32^&,
}

pub struct VkSubmitInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub wait_semaphore_count: u32,
    pub p_wait_semaphores: c_handle,
    pub p_wait_dst_stage_mask: c_handle,
    pub command_buffer_count: u32,
    pub p_command_buffers: c_handle^&,
    pub signal_semaphore_count: u32,
    pub p_signal_semaphores: c_handle,
}

#[align(16)]
pub struct Host3DVertex {
    pub x: f32,
    pub y: f32,
    pub z: f32,
    pub _pad0: f32,
    pub r: f32,
    pub g: f32,
    pub b: f32,
    pub a: f32,
}

// Verified Linux x86_64 C11 layout (28B, align 4) matching <vulkan/vulkan_core.h>
pub struct VkStencilOpState {
    pub fail_op: u32,
    pub pass_op: u32,
    pub depth_fail_op: u32,
    pub compare_op: u32,
    pub compare_mask: u32,
    pub write_mask: u32,
    pub reference: u32,
}

impl VkStencilOpState {
    pub fn zero() -> VkStencilOpState {
        return VkStencilOpState {
            fail_op: 0u32,
            pass_op: 0u32,
            depth_fail_op: 0u32,
            compare_op: 0u32,
            compare_mask: 0u32,
            write_mask: 0u32,
            reference: 0u32,
        };
    }
}

// Verified Linux x86_64 C11 layout (104B, align 8) matching <vulkan/vulkan_core.h>
pub struct VkPipelineDepthStencilStateCreateInfo {
    pub s_type: u32,
    pub p_next: c_handle,
    pub flags: u32,
    pub depth_test_enable: u32,
    pub depth_write_enable: u32,
    pub depth_compare_op: u32,
    pub depth_bounds_test_enable: u32,
    pub stencil_test_enable: u32,
    pub front: VkStencilOpState,
    pub back: VkStencilOpState,
    pub min_depth_bounds: f32,
    pub max_depth_bounds: f32,
}

// 48B #[align(16)] vertex matching `shaders/world_panel_3d.vert`:
//   location 0 (offset  0): vec3 in_pos   (+ 4B _pad0)
//   location 1 (offset 16): vec4 in_color (linear-light RGBA)
//   location 2 (offset 32): vec2 in_uv    (+ 8B _pad1/_pad2)
#[align(16)]
pub struct WorldPanel3DVertex {
    pub x: f32,
    pub y: f32,
    pub z: f32,
    pub _pad0: f32,
    pub r: f32,
    pub g: f32,
    pub b: f32,
    pub a: f32,
    pub u: f32,
    pub v: f32,
    pub _pad1: f32,
    pub _pad2: f32,
}

// ============================================================================
// Part 3: Strongly-Typed Vulkan `extern "C" fn(...)` Dispatch Table
//   - `VkZuiDeviceTable`: ONLY borrowed-device + in-pass recording calls.
//     NEVER loads vkCreateDevice, vkQueueSubmit, or vkCmdEndRenderPass!
//     All 37 device functions are loaded & null-checked ONCE in `load()`,
//     eliminating per-call `cast.<fn(...)>()` and `vk_call_*` wrappers.
// ============================================================================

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
// Every field is a verified non-null strongly-typed `extern "C" fn(...)` loaded once in `load()`.
pub struct VkZuiDeviceTable {
    pub create_buffer: extern "C" fn(c_handle, VkBufferCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_buffer: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub get_buf_mem_reqs: extern "C" fn(c_handle, u64, VkMemoryRequirements~&) -> (),
    pub alloc_memory: extern "C" fn(c_handle, VkMemoryAllocateInfo^&, c_handle, u64~&) -> i32,
    pub free_memory: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub bind_buf_mem: extern "C" fn(c_handle, u64, u64, u64) -> i32,
    pub map_memory: extern "C" fn(c_handle, u64, u64, u64, u32, c_handle~&) -> i32,
    pub unmap_memory: extern "C" fn(c_handle, u64) -> (),
    pub create_image: extern "C" fn(c_handle, VkImageCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_image: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub get_img_mem_reqs: extern "C" fn(c_handle, u64, VkMemoryRequirements~&) -> (),
    pub bind_img_mem: extern "C" fn(c_handle, u64, u64, u64) -> i32,
    pub create_image_view: extern "C" fn(c_handle, VkImageViewCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_image_view: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub create_sampler: extern "C" fn(c_handle, VkSamplerCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_sampler: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub create_shader_module: extern "C" fn(c_handle, VkShaderModuleCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_shader_module: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub create_desc_set_layout: extern "C" fn(c_handle, VkDescriptorSetLayoutCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_desc_set_layout: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub create_desc_pool: extern "C" fn(c_handle, VkDescriptorPoolCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_desc_pool: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub alloc_desc_sets: extern "C" fn(c_handle, VkDescriptorSetAllocateInfo^&, u64~&) -> i32,
    pub update_desc_sets: extern "C" fn(c_handle, u32, VkWriteDescriptorSet^&, u32, c_handle) -> (),
    pub create_pipeline_layout: extern "C" fn(c_handle, VkPipelineLayoutCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_pipeline_layout: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub create_graphics_pipelines: extern "C" fn(c_handle, u64, u32, VkGraphicsPipelineCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_pipeline: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub cmd_pipeline_barrier: extern "C" fn(c_handle, u32, u32, u32, u32, c_handle, u32, c_handle, u32, VkImageMemoryBarrier^&) -> (),
    pub cmd_copy_buf_to_img: extern "C" fn(c_handle, u64, u64, u32, u32, VkBufferImageCopy^&) -> (),
    pub cmd_bind_pipeline: extern "C" fn(c_handle, u32, u64) -> (),
    pub cmd_set_viewport: extern "C" fn(c_handle, u32, u32, VkViewport^&) -> (),
    pub cmd_set_scissor: extern "C" fn(c_handle, u32, u32, VkRect2D^&) -> (),
    pub cmd_push_constants: extern "C" fn(c_handle, u64, u32, u32, u32, c_handle) -> (),
    pub cmd_bind_desc_sets: extern "C" fn(c_handle, u32, u64, u32, u32, u64^&, u32, c_handle) -> (),
    pub cmd_bind_vertex_bufs: extern "C" fn(c_handle, u32, u32, u64^&, u64^&) -> (),
    pub cmd_draw: extern "C" fn(c_handle, u32, u32, u32, u32) -> (),
}

impl VkZuiDeviceTable {
    pub fn load(p_get_dev_proc: c_handle, dev: c_handle) -> Option<VkZuiDeviceTable> {
        var r_create_buffer = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateBuffer");
        var r_destroy_buffer = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyBuffer");
        var r_get_buf_mem_reqs = call_get_device_proc_addr(p_get_dev_proc, dev, "vkGetBufferMemoryRequirements");
        var r_alloc_memory = call_get_device_proc_addr(p_get_dev_proc, dev, "vkAllocateMemory");
        var r_free_memory = call_get_device_proc_addr(p_get_dev_proc, dev, "vkFreeMemory");
        var r_bind_buf_mem = call_get_device_proc_addr(p_get_dev_proc, dev, "vkBindBufferMemory");
        var r_map_memory = call_get_device_proc_addr(p_get_dev_proc, dev, "vkMapMemory");
        var r_unmap_memory = call_get_device_proc_addr(p_get_dev_proc, dev, "vkUnmapMemory");
        var r_create_image = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateImage");
        var r_destroy_image = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyImage");
        var r_get_img_mem_reqs = call_get_device_proc_addr(p_get_dev_proc, dev, "vkGetImageMemoryRequirements");
        var r_bind_img_mem = call_get_device_proc_addr(p_get_dev_proc, dev, "vkBindImageMemory");
        var r_create_image_view = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateImageView");
        var r_destroy_image_view = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyImageView");
        var r_create_sampler = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateSampler");
        var r_destroy_sampler = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroySampler");
        var r_create_shader_module = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateShaderModule");
        var r_destroy_shader_module = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyShaderModule");
        var r_create_desc_set_layout = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateDescriptorSetLayout");
        var r_destroy_desc_set_layout = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyDescriptorSetLayout");
        var r_create_desc_pool = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateDescriptorPool");
        var r_destroy_desc_pool = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyDescriptorPool");
        var r_alloc_desc_sets = call_get_device_proc_addr(p_get_dev_proc, dev, "vkAllocateDescriptorSets");
        var r_update_desc_sets = call_get_device_proc_addr(p_get_dev_proc, dev, "vkUpdateDescriptorSets");
        var r_create_pipeline_layout = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreatePipelineLayout");
        var r_destroy_pipeline_layout = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyPipelineLayout");
        var r_create_graphics_pipelines = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateGraphicsPipelines");
        var r_destroy_pipeline = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyPipeline");
        var r_cmd_pipeline_barrier = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdPipelineBarrier");
        var r_cmd_copy_buf_to_img = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdCopyBufferToImage");
        var r_cmd_bind_pipeline = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdBindPipeline");
        var r_cmd_set_viewport = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdSetViewport");
        var r_cmd_set_scissor = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdSetScissor");
        var r_cmd_push_constants = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdPushConstants");
        var r_cmd_bind_desc_sets = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdBindDescriptorSets");
        var r_cmd_bind_vertex_bufs = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdBindVertexBuffers");
        var r_cmd_draw = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdDraw");

        if r_create_buffer == c_null()
            || r_destroy_buffer == c_null()
            || r_get_buf_mem_reqs == c_null()
            || r_alloc_memory == c_null()
            || r_free_memory == c_null()
            || r_bind_buf_mem == c_null()
            || r_map_memory == c_null()
            || r_unmap_memory == c_null()
            || r_create_image == c_null()
            || r_destroy_image == c_null()
            || r_get_img_mem_reqs == c_null()
            || r_bind_img_mem == c_null()
            || r_create_image_view == c_null()
            || r_destroy_image_view == c_null()
            || r_create_sampler == c_null()
            || r_destroy_sampler == c_null()
            || r_create_shader_module == c_null()
            || r_destroy_shader_module == c_null()
            || r_create_desc_set_layout == c_null()
            || r_destroy_desc_set_layout == c_null()
            || r_create_desc_pool == c_null()
            || r_destroy_desc_pool == c_null()
            || r_alloc_desc_sets == c_null()
            || r_update_desc_sets == c_null()
            || r_create_pipeline_layout == c_null()
            || r_destroy_pipeline_layout == c_null()
            || r_create_graphics_pipelines == c_null()
            || r_destroy_pipeline == c_null()
            || r_cmd_pipeline_barrier == c_null()
            || r_cmd_copy_buf_to_img == c_null()
            || r_cmd_bind_pipeline == c_null()
            || r_cmd_set_viewport == c_null()
            || r_cmd_set_scissor == c_null()
            || r_cmd_push_constants == c_null()
            || r_cmd_bind_desc_sets == c_null()
            || r_cmd_bind_vertex_bufs == c_null()
            || r_cmd_draw == c_null()
        {
            return Option.<VkZuiDeviceTable>.None();
        }

        return Option.<VkZuiDeviceTable>.Some(VkZuiDeviceTable {
            create_buffer: trust { (r_create_buffer.^&.cast.<extern "C" fn(c_handle, VkBufferCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_buffer: trust { (r_destroy_buffer.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            get_buf_mem_reqs: trust { (r_get_buf_mem_reqs.^&.cast.<extern "C" fn(c_handle, u64, VkMemoryRequirements~&) -> ()>()).* },
            alloc_memory: trust { (r_alloc_memory.^&.cast.<extern "C" fn(c_handle, VkMemoryAllocateInfo^&, c_handle, u64~&) -> i32>()).* },
            free_memory: trust { (r_free_memory.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            bind_buf_mem: trust { (r_bind_buf_mem.^&.cast.<extern "C" fn(c_handle, u64, u64, u64) -> i32>()).* },
            map_memory: trust { (r_map_memory.^&.cast.<extern "C" fn(c_handle, u64, u64, u64, u32, c_handle~&) -> i32>()).* },
            unmap_memory: trust { (r_unmap_memory.^&.cast.<extern "C" fn(c_handle, u64) -> ()>()).* },
            create_image: trust { (r_create_image.^&.cast.<extern "C" fn(c_handle, VkImageCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_image: trust { (r_destroy_image.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            get_img_mem_reqs: trust { (r_get_img_mem_reqs.^&.cast.<extern "C" fn(c_handle, u64, VkMemoryRequirements~&) -> ()>()).* },
            bind_img_mem: trust { (r_bind_img_mem.^&.cast.<extern "C" fn(c_handle, u64, u64, u64) -> i32>()).* },
            create_image_view: trust { (r_create_image_view.^&.cast.<extern "C" fn(c_handle, VkImageViewCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_image_view: trust { (r_destroy_image_view.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            create_sampler: trust { (r_create_sampler.^&.cast.<extern "C" fn(c_handle, VkSamplerCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_sampler: trust { (r_destroy_sampler.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            create_shader_module: trust { (r_create_shader_module.^&.cast.<extern "C" fn(c_handle, VkShaderModuleCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_shader_module: trust { (r_destroy_shader_module.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            create_desc_set_layout: trust { (r_create_desc_set_layout.^&.cast.<extern "C" fn(c_handle, VkDescriptorSetLayoutCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_desc_set_layout: trust { (r_destroy_desc_set_layout.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            create_desc_pool: trust { (r_create_desc_pool.^&.cast.<extern "C" fn(c_handle, VkDescriptorPoolCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_desc_pool: trust { (r_destroy_desc_pool.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            alloc_desc_sets: trust { (r_alloc_desc_sets.^&.cast.<extern "C" fn(c_handle, VkDescriptorSetAllocateInfo^&, u64~&) -> i32>()).* },
            update_desc_sets: trust { (r_update_desc_sets.^&.cast.<extern "C" fn(c_handle, u32, VkWriteDescriptorSet^&, u32, c_handle) -> ()>()).* },
            create_pipeline_layout: trust { (r_create_pipeline_layout.^&.cast.<extern "C" fn(c_handle, VkPipelineLayoutCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_pipeline_layout: trust { (r_destroy_pipeline_layout.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            create_graphics_pipelines: trust { (r_create_graphics_pipelines.^&.cast.<extern "C" fn(c_handle, u64, u32, VkGraphicsPipelineCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_pipeline: trust { (r_destroy_pipeline.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            cmd_pipeline_barrier: trust { (r_cmd_pipeline_barrier.^&.cast.<extern "C" fn(c_handle, u32, u32, u32, u32, c_handle, u32, c_handle, u32, VkImageMemoryBarrier^&) -> ()>()).* },
            cmd_copy_buf_to_img: trust { (r_cmd_copy_buf_to_img.^&.cast.<extern "C" fn(c_handle, u64, u64, u32, u32, VkBufferImageCopy^&) -> ()>()).* },
            cmd_bind_pipeline: trust { (r_cmd_bind_pipeline.^&.cast.<extern "C" fn(c_handle, u32, u64) -> ()>()).* },
            cmd_set_viewport: trust { (r_cmd_set_viewport.^&.cast.<extern "C" fn(c_handle, u32, u32, VkViewport^&) -> ()>()).* },
            cmd_set_scissor: trust { (r_cmd_set_scissor.^&.cast.<extern "C" fn(c_handle, u32, u32, VkRect2D^&) -> ()>()).* },
            cmd_push_constants: trust { (r_cmd_push_constants.^&.cast.<extern "C" fn(c_handle, u64, u32, u32, u32, c_handle) -> ()>()).* },
            cmd_bind_desc_sets: trust { (r_cmd_bind_desc_sets.^&.cast.<extern "C" fn(c_handle, u32, u64, u32, u32, u64^&, u32, c_handle) -> ()>()).* },
            cmd_bind_vertex_bufs: trust { (r_cmd_bind_vertex_bufs.^&.cast.<extern "C" fn(c_handle, u32, u32, u64^&, u64^&) -> ()>()).* },
            cmd_draw: trust { (r_cmd_draw.^&.cast.<extern "C" fn(c_handle, u32, u32, u32, u32) -> ()>()).* },
        });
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
    var bci = VkBufferCreateInfo {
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
        return VkBufferAlloc.empty();
    }

    var reqs = VkMemoryRequirements { size: 0u64, alignment: 0u64, memory_type_bits: 0u32 };
    trust { (dt.get_buf_mem_reqs)(dev, buf, reqs.~&); }
    // HOST_VISIBLE (2) | HOST_COHERENT (4) = 6
    let mem_idx = mem_props.find_memory_type(reqs.memory_type_bits, 6u32);
    if mem_idx < 0 {
        trust { (dt.destroy_buffer)(dev, buf, c_null()); }
        return VkBufferAlloc.empty();
    }

    var mai = VkMemoryAllocateInfo {
        s_type: 5u32, // VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO
        p_next: c_null(),
        allocation_size: reqs.size,
        memory_type_index: u32(mem_idx),
    };

    var mem: u64 = 0u64;
    trust { rc = (dt.alloc_memory)(dev, mai.^&, c_null(), mem.~&); }
    if rc != 0 {
        trust { (dt.destroy_buffer)(dev, buf, c_null()); }
        return VkBufferAlloc.empty();
    }

    trust { rc = (dt.bind_buf_mem)(dev, buf, mem, 0u64); }
    if rc != 0 {
        trust {
            (dt.free_memory)(dev, mem, c_null());
            (dt.destroy_buffer)(dev, buf, c_null());
        }
        return VkBufferAlloc.empty();
    }

    var mapped: c_handle = c_null();
    trust { rc = (dt.map_memory)(dev, mem, 0u64, reqs.size, 0u32, mapped.~&); }
    if rc != 0 {
        trust {
            (dt.free_memory)(dev, mem, c_null());
            (dt.destroy_buffer)(dev, buf, c_null());
        }
        return VkBufferAlloc.empty();
    }

    return VkBufferAlloc { buf: buf, mem: mem, mapped: mapped, size: size };
}

fn destroy_buffer_alloc(dt: VkZuiDeviceTable^, dev: c_handle, a: VkBufferAlloc~) {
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
    let code_ptr = trust { (sl[0].^&).cast.<u32>() };
    var smci = VkShaderModuleCreateInfo {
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
    uploaded_rect_count: i64,
    uploaded_glyph_count: i64,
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
            uploaded_rect_count: 0,
            uploaded_glyph_count: 0,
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
    dt: Option<VkZuiDeviceTable>,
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
        trust {
            if vs_mod != 0u64 { (dt.destroy_shader_module)(dev, vs_mod, c_null()); }
            if fs_mod != 0u64 { (dt.destroy_shader_module)(dev, fs_mod, c_null()); }
        }
        return false;
    }

    // Push constant range: 16 bytes (vec2 viewport_px + vec2 _pad), VERTEX | FRAGMENT (17)
    var pcr = VkPushConstantRange { stage_flags: 17u32, offset: 0u32, size: 16u32 };
    var plci = VkPipelineLayoutCreateInfo {
        s_type: 30u32, // VK_STRUCTURE_TYPE_PIPELINE_LAYOUT_CREATE_INFO
        p_next: c_null(),
        flags: 0u32,
        set_layout_count: 0u32,
        p_set_layouts: c_null(),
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

    var stages: [VkPipelineShaderStageCreateInfo; 2] = [
        VkPipelineShaderStageCreateInfo {
            s_type: 18u32, p_next: c_null(), flags: 0u32, stage: 1u32, // VERTEX
            module: vs_mod, p_name: entry_ptr, p_specialization_info: c_null(),
        },
        VkPipelineShaderStageCreateInfo {
            s_type: 18u32, p_next: c_null(), flags: 0u32, stage: 16u32, // FRAGMENT
            module: fs_mod, p_name: entry_ptr, p_specialization_info: c_null(),
        },
    ];

    // Vertex binding 0: stride = 64B, VK_VERTEX_INPUT_RATE_INSTANCE (1)
    var vbind = VkVertexInputBindingDescription {
        binding: 0u32, stride: zui_gfx.gpu_rect_instance_stride(), input_rate: 1u32,
    };

    // 5 vertex attributes matching `manifest_rect_sdf()` EXACTLY
    var vattrs: [VkVertexInputAttributeDescription; 5] = [
        VkVertexInputAttributeDescription { location: 0u32, binding: 0u32, format: vk_format_r32g32b32a32_sfloat(), offset: 0u32 },
        VkVertexInputAttributeDescription { location: 1u32, binding: 0u32, format: vk_format_r32g32b32a32_sfloat(), offset: 16u32 },
        VkVertexInputAttributeDescription { location: 2u32, binding: 0u32, format: vk_format_r32g32b32a32_sfloat(), offset: 32u32 },
        VkVertexInputAttributeDescription { location: 3u32, binding: 0u32, format: vk_format_r32_sfloat(), offset: 48u32 },
        VkVertexInputAttributeDescription { location: 4u32, binding: 0u32, format: vk_format_r32_uint(), offset: 52u32 },
    ];

    var vi = VkPipelineVertexInputStateCreateInfo {
        s_type: 19u32, p_next: c_null(), flags: 0u32,
        vertex_binding_description_count: 1u32, p_vertex_binding_descriptions: vbind.^&,
        vertex_attribute_description_count: 5u32, p_vertex_attribute_descriptions: vattrs[0].^&,
    };
    var ia = VkPipelineInputAssemblyStateCreateInfo {
        s_type: 20u32, p_next: c_null(), flags: 0u32,
        topology: 3u32, // VK_PRIMITIVE_TOPOLOGY_TRIANGLE_LIST
        primitive_restart_enable: 0u32,
    };
    var vp_st = VkPipelineViewportStateCreateInfo {
        s_type: 22u32, p_next: c_null(), flags: 0u32,
        viewport_count: 1u32, p_viewports: c_null(),
        scissor_count: 1u32, p_scissors: c_null(),
    };
    var rast = VkPipelineRasterizationStateCreateInfo {
        s_type: 23u32, p_next: c_null(), flags: 0u32,
        depth_clamp_enable: 0u32, rasterizer_discard_enable: 0u32,
        polygon_mode: 0u32, // FILL
        cull_mode: 0u32,    // NONE
        front_face: 1u32,   // CLOCKWISE
        depth_bias_enable: 0u32,
        depth_bias_constant_factor: 0.0f32, depth_bias_clamp: 0.0f32, depth_bias_slope_factor: 0.0f32,
        line_width: 1.0f32,
    };
    var ms = VkPipelineMultisampleStateCreateInfo {
        s_type: 24u32, p_next: c_null(), flags: 0u32,
        rasterization_samples: 1u32, // VK_SAMPLE_COUNT_1_BIT
        sample_shading_enable: 0u32, min_sample_shading: 0.0f32,
        p_sample_mask: c_null(), alpha_to_coverage_enable: 0u32, alpha_to_one_enable: 0u32,
    };
    // Premultiplied alpha blending: SRC_ONE, ONE_MINUS_SRC_ALPHA, ADD
    var cba = VkPipelineColorBlendAttachmentState {
        blend_enable: 1u32,
        src_color_blend_factor: 1u32, dst_color_blend_factor: 7u32, color_blend_op: 0u32,
        src_alpha_blend_factor: 1u32, dst_alpha_blend_factor: 7u32, alpha_blend_op: 0u32,
        color_write_mask: 15u32,
    };
    var cb = VkPipelineColorBlendStateCreateInfo {
        s_type: 26u32, p_next: c_null(), flags: 0u32,
        logic_op_enable: 0u32, logic_op: 0u32,
        attachment_count: 1u32, p_attachments: cba.^&,
        blend_constants: [0.0f32, 0.0f32, 0.0f32, 0.0f32],
    };
    var dyn_vals: [u32; 2] = [0u32, 1u32]; // [VIEWPORT, SCISSOR]
    var dyn_st = VkPipelineDynamicStateCreateInfo {
        s_type: 27u32, p_next: c_null(), flags: 0u32,
        dynamic_state_count: 2u32, p_dynamic_states: dyn_vals[0].^&,
    };
    var gpci = VkGraphicsPipelineCreateInfo {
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
        trust {
            if vs_mod != 0u64 { (dt.destroy_shader_module)(dev, vs_mod, c_null()); }
            if fs_mod != 0u64 { (dt.destroy_shader_module)(dev, fs_mod, c_null()); }
        }
        return false;
    }

    var pcr = VkPushConstantRange { stage_flags: 17u32, offset: 0u32, size: 16u32 };
    var dsl_arr: [u64; 1] = [desc_set_layout];
    var plci = VkPipelineLayoutCreateInfo {
        s_type: 30u32, p_next: c_null(), flags: 0u32,
        set_layout_count: 1u32, p_set_layouts: u64_ptr_to_handle(dsl_arr[0].^&),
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

    var stages: [VkPipelineShaderStageCreateInfo; 2] = [
        VkPipelineShaderStageCreateInfo {
            s_type: 18u32, p_next: c_null(), flags: 0u32, stage: 1u32,
            module: vs_mod, p_name: entry_ptr, p_specialization_info: c_null(),
        },
        VkPipelineShaderStageCreateInfo {
            s_type: 18u32, p_next: c_null(), flags: 0u32, stage: 16u32,
            module: fs_mod, p_name: entry_ptr, p_specialization_info: c_null(),
        },
    ];

    var vbind = VkVertexInputBindingDescription {
        binding: 0u32, stride: zui_gfx.gpu_glyph_instance_stride(), input_rate: 1u32,
    };

    // 5 vertex attributes matching `manifest_glyph_quad()` & `zui_glyph_quad.vert` EXACTLY
    var vattrs: [VkVertexInputAttributeDescription; 5] = [
        VkVertexInputAttributeDescription { location: 0u32, binding: 0u32, format: vk_format_r32g32b32a32_sfloat(), offset: 0u32 },
        VkVertexInputAttributeDescription { location: 1u32, binding: 0u32, format: vk_format_r32g32b32a32_sfloat(), offset: 16u32 },
        VkVertexInputAttributeDescription { location: 2u32, binding: 0u32, format: vk_format_r32g32b32a32_sfloat(), offset: 32u32 },
        VkVertexInputAttributeDescription { location: 3u32, binding: 0u32, format: vk_format_r32_uint(), offset: 48u32 },
        VkVertexInputAttributeDescription { location: 4u32, binding: 0u32, format: vk_format_r32_uint(), offset: 52u32 },
    ];

    var vi = VkPipelineVertexInputStateCreateInfo {
        s_type: 19u32, p_next: c_null(), flags: 0u32,
        vertex_binding_description_count: 1u32, p_vertex_binding_descriptions: vbind.^&,
        vertex_attribute_description_count: 5u32, p_vertex_attribute_descriptions: vattrs[0].^&,
    };
    var ia = VkPipelineInputAssemblyStateCreateInfo {
        s_type: 20u32, p_next: c_null(), flags: 0u32, topology: 3u32, primitive_restart_enable: 0u32,
    };
    var vp_st = VkPipelineViewportStateCreateInfo {
        s_type: 22u32, p_next: c_null(), flags: 0u32,
        viewport_count: 1u32, p_viewports: c_null(), scissor_count: 1u32, p_scissors: c_null(),
    };
    var rast = VkPipelineRasterizationStateCreateInfo {
        s_type: 23u32, p_next: c_null(), flags: 0u32,
        depth_clamp_enable: 0u32, rasterizer_discard_enable: 0u32,
        polygon_mode: 0u32, cull_mode: 0u32, front_face: 1u32,
        depth_bias_enable: 0u32,
        depth_bias_constant_factor: 0.0f32, depth_bias_clamp: 0.0f32, depth_bias_slope_factor: 0.0f32,
        line_width: 1.0f32,
    };
    var ms = VkPipelineMultisampleStateCreateInfo {
        s_type: 24u32, p_next: c_null(), flags: 0u32,
        rasterization_samples: 1u32, sample_shading_enable: 0u32, min_sample_shading: 0.0f32,
        p_sample_mask: c_null(), alpha_to_coverage_enable: 0u32, alpha_to_one_enable: 0u32,
    };
    var cba = VkPipelineColorBlendAttachmentState {
        blend_enable: 1u32,
        src_color_blend_factor: 1u32, dst_color_blend_factor: 7u32, color_blend_op: 0u32,
        src_alpha_blend_factor: 1u32, dst_alpha_blend_factor: 7u32, alpha_blend_op: 0u32,
        color_write_mask: 15u32,
    };
    var cb = VkPipelineColorBlendStateCreateInfo {
        s_type: 26u32, p_next: c_null(), flags: 0u32,
        logic_op_enable: 0u32, logic_op: 0u32,
        attachment_count: 1u32, p_attachments: cba.^&,
        blend_constants: [0.0f32, 0.0f32, 0.0f32, 0.0f32],
    };
    var dyn_vals: [u32; 2] = [0u32, 1u32];
    var dyn_st = VkPipelineDynamicStateCreateInfo {
        s_type: 27u32, p_next: c_null(), flags: 0u32,
        dynamic_state_count: 2u32, p_dynamic_states: dyn_vals[0].^&,
    };
    var gpci = VkGraphicsPipelineCreateInfo {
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
    pub fn try_target_encoding(self^) -> Option<TargetColorEncoding> {
        return try_encoding_from_vk_format(self.color_format);
    }

    pub fn try_target_channel_order(self^) -> Option<TargetChannelOrder> {
        return try_channel_order_from_vk_format(self.color_format);
    }

    pub fn target_encoding(self^) -> TargetColorEncoding {
        return encoding_from_vk_format(self.color_format);
    }

    pub fn target_channel_order(self^) -> TargetChannelOrder {
        return channel_order_from_vk_format(self.color_format);
    }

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
        let fmt_info = inspect_offscreen_color_format(color_format);
        let dt_opt = VkZuiDeviceTable.load(p_get_dev_proc, borrowed_device);
        let dev_id_raw = c_handle_to_u64(borrowed_device);
        let dev_id = if dev_id_raw != 0u64 { dev_id_raw } else { 1u64 };
        var r = ZuiVulkanRenderer {
            initialized: false,
            color_format: color_format,
            renderer_id: explicit_renderer_id,
            device_id: dev_id,
            borrowed_device: borrowed_device,
            borrowed_render_pass: borrowed_render_pass,
            dt: dt_opt,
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
        // Explicit runtime endianness + 64B stride + 16B alignment + supported format guard!
        if !fmt_info.supported
            || !zui_gfx.verify_gpu_instance_abi_layout()
            || borrowed_device == c_null()
            || borrowed_render_pass == 0u64
        {
            return r;
        }
        let dt = r.dt match {
            Option.Some(t) => { t }
            Option.None() => { return r; }
        };

        let resolved_dir = resolve_shader_dir(shader_dir);
        let dir_sl = resolved_dir.as_slice();
        var rc: i32 = -1;

        // 1. Create R8_UNORM 256x256 glyph atlas VkImage + VkImageView + VkSampler + staging buffer
        var ici = VkImageCreateInfo {
            s_type: 14u32, // VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO
            p_next: c_null(),
            flags: 0u32,
            image_type: 1u32, // VK_IMAGE_TYPE_2D
            format: vk_format_r8_unorm(),
            extent: VkExtent3D { width: 256u32, height: 256u32, depth: 1u32 },
            mip_levels: 1u32,
            array_layers: 1u32,
            samples: 1u32, // VK_SAMPLE_COUNT_1_BIT
            tiling: 0u32,  // VK_IMAGE_TILING_OPTIMAL
            usage: 6u32,   // TRANSFER_DST (2) | SAMPLED (4)
            sharing_mode: 0u32, // VK_SHARING_MODE_EXCLUSIVE
            queue_family_index_count: 0u32,
            p_queue_family_indices: c_null(),
            initial_layout: 0u32, // VK_IMAGE_LAYOUT_UNDEFINED
        };
        trust { rc = (dt.create_image)(borrowed_device, ici.^&, c_null(), r.atlas_image.~&); }
        if rc != 0 {
            r.destroy();
            return r;
        }
        var ireqs = VkMemoryRequirements { size: 0u64, alignment: 0u64, memory_type_bits: 0u32 };
        trust { (dt.get_img_mem_reqs)(borrowed_device, r.atlas_image, ireqs.~&); }
        var imem_idx = r.mem_props.find_memory_type(ireqs.memory_type_bits, 1u32); // DEVICE_LOCAL
        if imem_idx < 0 { imem_idx = r.mem_props.find_memory_type(ireqs.memory_type_bits, 0u32); }
        if imem_idx < 0 {
            r.destroy();
            return r;
        }
        var imai = VkMemoryAllocateInfo {
            s_type: 5u32,
            p_next: c_null(),
            allocation_size: ireqs.size,
            memory_type_index: u32(imem_idx),
        };
        trust { rc = (dt.alloc_memory)(borrowed_device, imai.^&, c_null(), r.atlas_mem.~&); }
        if rc != 0 {
            r.destroy();
            return r;
        }
        trust { rc = (dt.bind_img_mem)(borrowed_device, r.atlas_image, r.atlas_mem, 0u64); }
        if rc != 0 {
            r.destroy();
            return r;
        }

        var ivci = VkImageViewCreateInfo {
            s_type: 15u32,
            p_next: c_null(),
            flags: 0u32,
            image: r.atlas_image,
            view_type: 1u32, // VK_IMAGE_VIEW_TYPE_2D
            format: vk_format_r8_unorm(),
            components: VkComponentMapping { r: 0u32, g: 0u32, b: 0u32, a: 0u32 },
            subresource_range: VkImageSubresourceRange {
                aspect_mask: 1u32, base_mip_level: 0u32, level_count: 1u32,
                base_array_layer: 0u32, layer_count: 1u32,
            },
        };
        trust { rc = (dt.create_image_view)(borrowed_device, ivci.^&, c_null(), r.atlas_view.~&); }
        if rc != 0 {
            r.destroy();
            return r;
        }

        var sci = VkSamplerCreateInfo {
            s_type: 31u32, p_next: c_null(), flags: 0u32,
            mag_filter: 1u32, min_filter: 1u32, // LINEAR
            mipmap_mode: 0u32,                  // NEAREST
            address_mode_u: 2u32, address_mode_v: 2u32, address_mode_w: 2u32, // CLAMP_TO_EDGE
            mip_lod_bias: 0.0f32, anisotropy_enable: 0u32, max_anisotropy: 0.0f32,
            compare_enable: 0u32, compare_op: 0u32,
            min_lod: 0.0f32, max_lod: 1.0f32,
            border_color: 0u32, unnormalized_coordinates: 0u32,
        };
        trust { rc = (dt.create_sampler)(borrowed_device, sci.^&, c_null(), r.atlas_sampler.~&); }
        if rc != 0 {
            r.destroy();
            return r;
        }

        r.atlas_staging = create_host_visible_buffer(dt^, borrowed_device, r.mem_props^, 65536u64, 1u32); // TRANSFER_SRC
        if r.atlas_staging.buf == 0u64 {
            r.destroy();
            return r;
        }

        // 2. Descriptor set layout (binding 0 = combined_image_sampler in FRAGMENT stage), pool, set
        var dslb = VkDescriptorSetLayoutBinding {
            binding: 0u32,
            descriptor_type: 1u32, // VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER
            descriptor_count: 1u32,
            stage_flags: 16u32,    // VK_SHADER_STAGE_FRAGMENT_BIT
            p_immutable_samplers: c_null(),
        };
        var dslci = VkDescriptorSetLayoutCreateInfo {
            s_type: 32u32, p_next: c_null(), flags: 0u32,
            binding_count: 1u32, p_bindings: dslb.^&,
        };
        trust { rc = (dt.create_desc_set_layout)(borrowed_device, dslci.^&, c_null(), r.glyph_desc_set_layout.~&); }
        if rc != 0 {
            r.destroy();
            return r;
        }

        var dps = VkDescriptorPoolSize { desc_type: 1u32, descriptor_count: 1u32 };
        var dpci = VkDescriptorPoolCreateInfo {
            s_type: 33u32, p_next: c_null(), flags: 0u32,
            max_sets: 1u32, pool_size_count: 1u32, p_pool_sizes: dps.^&,
        };
        trust { rc = (dt.create_desc_pool)(borrowed_device, dpci.^&, c_null(), r.glyph_desc_pool.~&); }
        if rc != 0 {
            r.destroy();
            return r;
        }

        var dsl_one: [u64; 1] = [r.glyph_desc_set_layout];
        var dsai = VkDescriptorSetAllocateInfo {
            s_type: 34u32, p_next: c_null(),
            descriptor_pool: r.glyph_desc_pool,
            descriptor_set_count: 1u32,
            p_set_layouts: dsl_one[0].^&,
        };
        trust { rc = (dt.alloc_desc_sets)(borrowed_device, dsai.^&, r.glyph_desc_set.~&); }
        if rc != 0 {
            r.destroy();
            return r;
        }

        // Write descriptor set binding 0 -> (atlas_sampler, atlas_view, SHADER_READ_ONLY_OPTIMAL)
        var dii = VkDescriptorImageInfo {
            sampler: r.atlas_sampler,
            image_view: r.atlas_view,
            image_layout: 5u32, // VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
        };
        var wds = VkWriteDescriptorSet {
            s_type: 35u32, p_next: c_null(),
            dst_set: r.glyph_desc_set,
            dst_binding: 0u32, dst_array_element: 0u32,
            descriptor_count: 1u32, descriptor_type: 1u32,
            p_image_info: dii.^&,
            p_buffer_info: c_null(), p_texel_buffer_view: c_null(),
        };
        trust { (dt.update_desc_sets)(borrowed_device, 1u32, wds.^&, 0u32, c_null()); }

        // 3. Create triple-buffered lease-owned GPU upload slots (each holds 4096 rects + 4096 glyphs)
        let rect_buf_bytes = r.max_rect_instances_per_slot * 64u64;
        let glyph_buf_bytes = r.max_glyph_instances_per_slot * 64u64;
        var si: i64 = 0;
        while si < 3 {
            let rb = create_host_visible_buffer(dt^, borrowed_device, r.mem_props^, rect_buf_bytes, 128u32); // VERTEX_BUFFER
            let gb = create_host_visible_buffer(dt^, borrowed_device, r.mem_props^, glyph_buf_bytes, 128u32);
            if rb.buf == 0u64 || gb.buf == 0u64 {
                var trb = rb;
                var tgb = gb;
                destroy_buffer_alloc(dt^, borrowed_device, trb~);
                destroy_buffer_alloc(dt^, borrowed_device, tgb~);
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
                uploaded_rect_count: 0,
                uploaded_glyph_count: 0,
                rect_buf: rb,
                glyph_buf: gb,
            });
            si += 1;
        }

        // 4. Cold pipeline creation (measured in microseconds!)
        let t0_ns = monotonic_now_ns();
        let ok_rect = build_rect_sdf_pipeline(
            dt^, borrowed_device, borrowed_render_pass, dir_sl,
            r.rect_pipeline_layout~, r.rect_pipeline~
        );
        let ok_glyph = build_glyph_quad_pipeline(
            dt^, borrowed_device, borrowed_render_pass, r.glyph_desc_set_layout, dir_sl,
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

    // Lease-validated, Prepared-only, capacity-bounded readback of uploaded rect instance bytes.
    // Strictly rejects non-Prepared (Free/Submitted/Completed/Cancelled), foreign, stale, negative,
    // or out-of-bounds reads BEFORE multiplying `count * 64` or touching mapped Vulkan memory.
    pub fn read_prepared_rect_bytes(self^, lease: GpuFrameLease, count: i64) -> Vec<u8> {
        if !self.validate_lease_slot(lease, 1u32) || count <= 0 {
            return Vec.new();
        }
        let slot = self.slots.as_slice()[lease.slot_index];
        if slot.rect_buf.mapped == c_null() {
            return Vec.new();
        }
        let max_rects = slot.rect_buf.size / 64u64;
        if count > slot.uploaded_rect_count || u64(count) > max_rects {
            return Vec.new();
        }
        return copy_mapped_to_vec(slot.rect_buf.mapped, count * 64);
    }

    // Lease-validated, Prepared-only, capacity-bounded readback of uploaded glyph instance bytes.
    // Strictly rejects non-Prepared (Free/Submitted/Completed/Cancelled), foreign, stale, negative,
    // or out-of-bounds reads BEFORE multiplying `count * 64` or touching mapped Vulkan memory.
    pub fn read_prepared_glyph_bytes(self^, lease: GpuFrameLease, count: i64) -> Vec<u8> {
        if !self.validate_lease_slot(lease, 1u32) || count <= 0 {
            return Vec.new();
        }
        let slot = self.slots.as_slice()[lease.slot_index];
        if slot.glyph_buf.mapped == c_null() {
            return Vec.new();
        }
        let max_glyphs = slot.glyph_buf.size / 64u64;
        if count > slot.uploaded_glyph_count || u64(count) > max_glyphs {
            return Vec.new();
        }
        return copy_mapped_to_vec(slot.glyph_buf.mapped, count * 64);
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
        if !self.initialized || ticket_id == 0u64 || !zui_gfx.verify_gpu_instance_abi_layout() {
            return PreparedGpuFrame.failed(zui_gfx.GpuPrepareStatus.InvalidState);
        }
        let dt = self.dt match {
            Option.Some(t) => { t }
            Option.None() => { return PreparedGpuFrame.failed(zui_gfx.GpuPrepareStatus.InvalidState); }
        };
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

        let slot_ro = self.slots.as_slice()[slot_idx];
        let rect_mapped = slot_ro.rect_buf.mapped;
        let rect_buf_size = slot_ro.rect_buf.size;
        let glyph_mapped = slot_ro.glyph_buf.mapped;
        let glyph_buf_size = slot_ro.glyph_buf.size;
        if (rects.len() > 0 && (rect_mapped == c_null() || u64(rects.len()) > rect_buf_size / 64u64))
            || (greqs.len() > 0 && (glyph_mapped == c_null() || u64(greqs.len()) > glyph_buf_size / 64u64))
        {
            return PreparedGpuFrame.failed(zui_gfx.GpuPrepareStatus.CapacityExceeded);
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

                let atlas_range = VkImageSubresourceRange {
                    aspect_mask: 1u32, base_mip_level: 0u32, level_count: 1u32,
                    base_array_layer: 0u32, layer_count: 1u32,
                };
                // Barrier 1: oldLayout (UNDEFINED or SHADER_READ_ONLY) -> TRANSFER_DST_OPTIMAL
                var b1 = VkImageMemoryBarrier {
                    s_type: 45u32, // VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER
                    p_next: c_null(),
                    src_access_mask: if self.atlas_gpu_committed { 32u32 } else { 0u32 },
                    dst_access_mask: 4096u32, // TRANSFER_WRITE
                    old_layout: if self.atlas_gpu_committed { 5u32 } else { 0u32 },
                    new_layout: 7u32, // TRANSFER_DST_OPTIMAL
                    src_queue_family_index: 4294967295u32, // VK_QUEUE_FAMILY_IGNORED
                    dst_queue_family_index: 4294967295u32,
                    image: self.atlas_image,
                    subresource_range: atlas_range,
                };
                var region = VkBufferImageCopy {
                    buffer_offset: 0u64,
                    buffer_row_length: 0u32,
                    buffer_image_height: 0u32,
                    image_subresource: VkImageSubresourceLayers {
                        aspect_mask: 1u32, mip_level: 0u32, base_array_layer: 0u32, layer_count: 1u32,
                    },
                    image_offset: VkOffset3D { x: 0, y: 0, z: 0 },
                    image_extent: VkExtent3D {
                        width: u32(self.atlas_cpu.width),
                        height: u32(self.atlas_cpu.height),
                        depth: 1u32,
                    },
                };
                // Barrier 2: TRANSFER_DST_OPTIMAL -> SHADER_READ_ONLY_OPTIMAL
                var b2 = VkImageMemoryBarrier {
                    s_type: 45u32,
                    p_next: c_null(),
                    src_access_mask: 4096u32, // TRANSFER_WRITE
                    dst_access_mask: 32u32,   // SHADER_READ
                    old_layout: 7u32,         // TRANSFER_DST_OPTIMAL
                    new_layout: 5u32,         // SHADER_READ_ONLY_OPTIMAL
                    src_queue_family_index: 4294967295u32,
                    dst_queue_family_index: 4294967295u32,
                    image: self.atlas_image,
                    subresource_range: atlas_range,
                };
                let src_stage1 = if self.atlas_gpu_committed { 128u32 } else { 1u32 }; // FRAGMENT_SHADER or TOP_OF_PIPE
                trust {
                    (dt.cmd_pipeline_barrier)(
                        prepass_cmd, src_stage1, 4096u32, 0u32, 0u32, c_null(), 0u32, c_null(), 1u32, b1.^&
                    );
                    (dt.cmd_copy_buf_to_img)(
                        prepass_cmd, self.atlas_staging.buf, self.atlas_image, 7u32, 1u32, region.^&
                    );
                    (dt.cmd_pipeline_barrier)(
                        prepass_cmd, 4096u32, 128u32, 0u32, 0u32, c_null(), 0u32, c_null(), 1u32, b2.^&
                    );
                }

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

        // 2. Resolve each `PreparedGpuBatches.glyph_requests` entry into a typed #[align(16)] 64B
        //    `GpuGlyphInstanceV1` and write it directly into mapped VRAM at checked offset `gi * 64`
        //    (0 transient `Vec<GpuGlyphInstanceV1>` allocation, 0 temp `Vec<u8>`).
        var gpu_ready_glyphs: u32 = 0u32;
        var degraded: u64 = 0u64;
        var gi: i64 = 0;
        while gi < greqs.len() {
            let req = greqs[gi];
            let atlas_idx = self.atlas_cpu.find_gpu_ready_for_lease(
                req.font, req.glyph_id, req.pixel_size_q4, lease
            );
            let glyph_inst = if atlas_idx >= 0 {
                let ae = self.atlas_cpu.entries.as_slice()[atlas_idx];
                let gx = req.baseline_x_px + f64(ae.bearing_x);
                let gy = req.baseline_y_px - f64(ae.bearing_y);
                let dst_r = zui_abi.RectF.new(gx, gy, f64(ae.w), f64(ae.h));
                gpu_ready_glyphs += 1u32;
                zui_gfx.GpuGlyphInstanceV1.new(
                    dst_r, ae.u0, ae.v0, ae.u1, ae.v1, req.color, 0u32, 0u32
                )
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
                degraded += 1u64;
                self.degraded_missing_glyphs_total += 1u64;
                zui_gfx.GpuGlyphInstanceV1.degraded_fallback(dst_r, req.color)
            };
            let _ = write_glyph_to_mapped_at(glyph_mapped, glyph_buf_size, gi, glyph_inst);
            gi += 1;
        }

        // 3. Copy authoritative ordered batch slices from `zui_gfx.PreparedGpuBatches`
        let src_batches = gpu_batches.batches.as_slice();
        var batches: Vec<zui_gfx.GpuBatchSlice> = Vec.new();
        let _ = batches.reserve(src_batches.len());
        var bi: i64 = 0;
        while bi < src_batches.len() {
            batches.push(src_batches[bi]);
            bi += 1;
        }

        // 4. Upload `gpu_batches.rect_instances` via 1 direct bulk `memcpy` into mapped VRAM (0 temp `Vec<u8>`)
        //    and finalize Reserved lease-owned slot metadata (glyph instances were already written directly above).
        let _ = copy_rects_to_mapped(rect_mapped, rect_buf_size, rects);
        let slot_sl = self.slots.as_mut_slice();
        slot_sl[slot_idx].state = 1u32; // Reserved / Prepared
        slot_sl[slot_idx].renderer_id = self.renderer_id;
        slot_sl[slot_idx].device_id = self.device_id;
        slot_sl[slot_idx].ticket_id = ticket_id;
        slot_sl[slot_idx].lease_gen = lease_gen;
        slot_sl[slot_idx].holds_atlas_staging = holds_staging;
        slot_sl[slot_idx].uploaded_rect_count = rects.len();
        slot_sl[slot_idx].uploaded_glyph_count = greqs.len();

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
    // and then uploads into a Vulkan ring slot via `prepare_prepared_batches_before_pass`.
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
        let dt = self.dt match {
            Option.Some(t) => { t }
            Option.None() => { return false; }
        };
        let lease = prepared.lease;
        if lease.slot_index != prepared.slot_index || !self.validate_lease_slot(lease, 1u32) {
            return false;
        }
        let slot = self.slots.as_slice()[lease.slot_index];

        // Reuse cached pipelines (zero runtime pipeline creation during recording!)
        self.pipeline_cache_hits += 1u64;

        var vp = VkViewport {
            x: 0.0f32, y: 0.0f32,
            width: f32(viewport_w), height: f32(viewport_h),
            min_depth: 0.0f32, max_depth: 1.0f32,
        };
        trust { (dt.cmd_set_viewport)(cmd_buf, 0u32, 1u32, vp.^&); }

        var pc = ZuiPushConstants {
            viewport_w: f32(viewport_w),
            viewport_h: f32(viewport_h),
            _pad0: 0.0f32,
            _pad1: 0.0f32,
        };
        let pc_ptr = f32_ptr_to_handle(pc.viewport_w.^&);
        var zero_off: u64 = 0u64;
        var rect_vbuf: u64 = slot.rect_buf.buf;
        var glyph_vbuf: u64 = slot.glyph_buf.buf;
        var glyph_dset: u64 = self.glyph_desc_set;

        let bs = prepared.batches.as_slice();
        var i: i64 = 0;
        while i < bs.len() {
            let b = bs[i];
            let sx0 = zui_abi.i64_clamp(b.clip_px.x, 0, i64(viewport_w));
            let sy0 = zui_abi.i64_clamp(b.clip_px.y, 0, i64(viewport_h));
            let sx1 = zui_abi.i64_clamp(b.clip_px.x + b.clip_px.w, 0, i64(viewport_w));
            let sy1 = zui_abi.i64_clamp(b.clip_px.y + b.clip_px.h, 0, i64(viewport_h));
            if sx1 > sx0 && sy1 > sy0 && b.instance_count > 0u32 {
                var sc = VkRect2D {
                    offset: VkOffset2D { x: i32(sx0), y: i32(sy0) },
                    extent: VkExtent2D { width: u32(sx1 - sx0), height: u32(sy1 - sy0) },
                };
                trust { (dt.cmd_set_scissor)(cmd_buf, 0u32, 1u32, sc.^&); }

                b.shader match {
                    zui_gfx.GpuBatchShaderKind.RectSdf => {
                        trust {
                            (dt.cmd_bind_pipeline)(cmd_buf, 0u32, self.rect_pipeline);
                            (dt.cmd_push_constants)(cmd_buf, self.rect_pipeline_layout, 17u32, 0u32, 16u32, pc_ptr);
                            (dt.cmd_bind_vertex_bufs)(cmd_buf, 0u32, 1u32, rect_vbuf.^&, zero_off.^&);
                            (dt.cmd_draw)(cmd_buf, 6u32, b.instance_count, 0u32, b.first_instance);
                        }
                    }
                    zui_gfx.GpuBatchShaderKind.GlyphQuad => {
                        trust {
                            (dt.cmd_bind_pipeline)(cmd_buf, 0u32, self.glyph_pipeline);
                            (dt.cmd_push_constants)(cmd_buf, self.glyph_pipeline_layout, 17u32, 0u32, 16u32, pc_ptr);
                            (dt.cmd_bind_desc_sets)(cmd_buf, 0u32, self.glyph_pipeline_layout, 0u32, 1u32, glyph_dset.^&, 0u32, c_null());
                            (dt.cmd_bind_vertex_bufs)(cmd_buf, 0u32, 1u32, glyph_vbuf.^&, zero_off.^&);
                            (dt.cmd_draw)(cmd_buf, 6u32, b.instance_count, 0u32, b.first_instance);
                        }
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
        ss[idx].uploaded_rect_count = 0;
        ss[idx].uploaded_glyph_count = 0;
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
        ss[idx].uploaded_rect_count = 0;
        ss[idx].uploaded_glyph_count = 0;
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
        let dt = self.dt match {
            Option.Some(t) => { t }
            Option.None() => {
                self.initialized = false;
                self.destroy_deferred = false;
                self.destroyed_gpu_resources = true;
                return;
            }
        };
        let dev = self.borrowed_device;
        var i: i64 = 0;
        while i < self.slots.len() {
            let ss = self.slots.as_mut_slice();
            destroy_buffer_alloc(dt^, dev, ss[i].rect_buf~);
            destroy_buffer_alloc(dt^, dev, ss[i].glyph_buf~);
            i += 1;
        }
        self.slots.clear();
        destroy_buffer_alloc(dt^, dev, self.atlas_staging~);

        trust {
            if self.rect_pipeline != 0u64 { (dt.destroy_pipeline)(dev, self.rect_pipeline, c_null()); }
            if self.rect_pipeline_layout != 0u64 { (dt.destroy_pipeline_layout)(dev, self.rect_pipeline_layout, c_null()); }
            if self.glyph_pipeline != 0u64 { (dt.destroy_pipeline)(dev, self.glyph_pipeline, c_null()); }
            if self.glyph_pipeline_layout != 0u64 { (dt.destroy_pipeline_layout)(dev, self.glyph_pipeline_layout, c_null()); }
            if self.glyph_desc_pool != 0u64 { (dt.destroy_desc_pool)(dev, self.glyph_desc_pool, c_null()); }
            if self.glyph_desc_set_layout != 0u64 { (dt.destroy_desc_set_layout)(dev, self.glyph_desc_set_layout, c_null()); }
            if self.atlas_sampler != 0u64 { (dt.destroy_sampler)(dev, self.atlas_sampler, c_null()); }
            if self.atlas_view != 0u64 { (dt.destroy_image_view)(dev, self.atlas_view, c_null()); }
            if self.atlas_image != 0u64 { (dt.destroy_image)(dev, self.atlas_image, c_null()); }
            if self.atlas_mem != 0u64 { (dt.free_memory)(dev, self.atlas_mem, c_null()); }
        }
        self.rect_pipeline = 0u64;
        self.rect_pipeline_layout = 0u64;
        self.glyph_pipeline = 0u64;
        self.glyph_pipeline_layout = 0u64;
        self.glyph_desc_pool = 0u64;
        self.glyph_desc_set_layout = 0u64;
        self.atlas_sampler = 0u64;
        self.atlas_view = 0u64;
        self.atlas_image = 0u64;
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
    pub target_encoding: TargetColorEncoding,
    pub channel_order: TargetChannelOrder,
    pub adapter: VulkanAdapterInfo,
    pub raw_pixels: Vec<u8>,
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
            target_format: vk_format_r8g8b8a8_srgb(),
            target_encoding: TargetColorEncoding.Srgb8,
            channel_order: TargetChannelOrder.Rgba,
            adapter: VulkanAdapterInfo.empty(),
            raw_pixels: Vec.new(),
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

// Host-only Vulkan device dispatch table (owned strictly by host contexts, NEVER held or loaded by `ZuiVulkanRenderer`).
pub struct VkHostDeviceTable {
    pub destroy_device: extern "C" fn(c_handle, c_handle) -> (),
    pub get_device_queue: extern "C" fn(c_handle, u32, u32, c_handle~&) -> (),
    pub device_wait_idle: extern "C" fn(c_handle) -> i32,
    pub create_cmd_pool: extern "C" fn(c_handle, VkCommandPoolCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_cmd_pool: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub alloc_cmd_bufs: extern "C" fn(c_handle, VkCommandBufferAllocateInfo^&, c_handle~&) -> i32,
    pub reset_cmd_buf: extern "C" fn(c_handle, u32) -> i32,
    pub begin_cmd_buf: extern "C" fn(c_handle, VkCommandBufferBeginInfo^&) -> i32,
    pub end_cmd_buf: extern "C" fn(c_handle) -> i32,
    pub queue_submit: extern "C" fn(c_handle, u32, VkSubmitInfo^&, u64) -> i32,
    pub create_fence: extern "C" fn(c_handle, VkFenceCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_fence: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub wait_for_fences: extern "C" fn(c_handle, u32, u64^&, u32, u64) -> i32,
    pub reset_fences: extern "C" fn(c_handle, u32, u64^&) -> i32,
    pub create_render_pass: extern "C" fn(c_handle, VkRenderPassCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_render_pass: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub create_framebuffer: extern "C" fn(c_handle, VkFramebufferCreateInfo^&, c_handle, u64~&) -> i32,
    pub destroy_framebuffer: extern "C" fn(c_handle, u64, c_handle) -> (),
    pub cmd_begin_render_pass: extern "C" fn(c_handle, VkRenderPassBeginInfo^&, u32) -> (),
    pub cmd_end_render_pass: extern "C" fn(c_handle) -> (),
    pub cmd_copy_img_to_buf: extern "C" fn(c_handle, u64, u32, u64, u32, VkBufferImageCopy^&) -> (),
}

impl VkHostDeviceTable {
    pub fn load(p_get_dev_proc: c_handle, dev: c_handle) -> Option<VkHostDeviceTable> {
        var r_destroy_device = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyDevice");
        var r_get_device_queue = call_get_device_proc_addr(p_get_dev_proc, dev, "vkGetDeviceQueue");
        var r_device_wait_idle = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDeviceWaitIdle");
        var r_create_cmd_pool = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateCommandPool");
        var r_destroy_cmd_pool = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyCommandPool");
        var r_alloc_cmd_bufs = call_get_device_proc_addr(p_get_dev_proc, dev, "vkAllocateCommandBuffers");
        var r_reset_cmd_buf = call_get_device_proc_addr(p_get_dev_proc, dev, "vkResetCommandBuffer");
        var r_begin_cmd_buf = call_get_device_proc_addr(p_get_dev_proc, dev, "vkBeginCommandBuffer");
        var r_end_cmd_buf = call_get_device_proc_addr(p_get_dev_proc, dev, "vkEndCommandBuffer");
        var r_queue_submit = call_get_device_proc_addr(p_get_dev_proc, dev, "vkQueueSubmit");
        var r_create_fence = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateFence");
        var r_destroy_fence = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyFence");
        var r_wait_for_fences = call_get_device_proc_addr(p_get_dev_proc, dev, "vkWaitForFences");
        var r_reset_fences = call_get_device_proc_addr(p_get_dev_proc, dev, "vkResetFences");
        var r_create_render_pass = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateRenderPass");
        var r_destroy_render_pass = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyRenderPass");
        var r_create_framebuffer = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCreateFramebuffer");
        var r_destroy_framebuffer = call_get_device_proc_addr(p_get_dev_proc, dev, "vkDestroyFramebuffer");
        var r_cmd_begin_render_pass = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdBeginRenderPass");
        var r_cmd_end_render_pass = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdEndRenderPass");
        var r_cmd_copy_img_to_buf = call_get_device_proc_addr(p_get_dev_proc, dev, "vkCmdCopyImageToBuffer");

        if r_destroy_device == c_null()
            || r_get_device_queue == c_null()
            || r_device_wait_idle == c_null()
            || r_create_cmd_pool == c_null()
            || r_destroy_cmd_pool == c_null()
            || r_alloc_cmd_bufs == c_null()
            || r_reset_cmd_buf == c_null()
            || r_begin_cmd_buf == c_null()
            || r_end_cmd_buf == c_null()
            || r_queue_submit == c_null()
            || r_create_fence == c_null()
            || r_destroy_fence == c_null()
            || r_wait_for_fences == c_null()
            || r_reset_fences == c_null()
            || r_create_render_pass == c_null()
            || r_destroy_render_pass == c_null()
            || r_create_framebuffer == c_null()
            || r_destroy_framebuffer == c_null()
            || r_cmd_begin_render_pass == c_null()
            || r_cmd_end_render_pass == c_null()
            || r_cmd_copy_img_to_buf == c_null()
        {
            return Option.<VkHostDeviceTable>.None();
        }

        return Option.<VkHostDeviceTable>.Some(VkHostDeviceTable {
            destroy_device: trust { (r_destroy_device.^&.cast.<extern "C" fn(c_handle, c_handle) -> ()>()).* },
            get_device_queue: trust { (r_get_device_queue.^&.cast.<extern "C" fn(c_handle, u32, u32, c_handle~&) -> ()>()).* },
            device_wait_idle: trust { (r_device_wait_idle.^&.cast.<extern "C" fn(c_handle) -> i32>()).* },
            create_cmd_pool: trust { (r_create_cmd_pool.^&.cast.<extern "C" fn(c_handle, VkCommandPoolCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_cmd_pool: trust { (r_destroy_cmd_pool.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            alloc_cmd_bufs: trust { (r_alloc_cmd_bufs.^&.cast.<extern "C" fn(c_handle, VkCommandBufferAllocateInfo^&, c_handle~&) -> i32>()).* },
            reset_cmd_buf: trust { (r_reset_cmd_buf.^&.cast.<extern "C" fn(c_handle, u32) -> i32>()).* },
            begin_cmd_buf: trust { (r_begin_cmd_buf.^&.cast.<extern "C" fn(c_handle, VkCommandBufferBeginInfo^&) -> i32>()).* },
            end_cmd_buf: trust { (r_end_cmd_buf.^&.cast.<extern "C" fn(c_handle) -> i32>()).* },
            queue_submit: trust { (r_queue_submit.^&.cast.<extern "C" fn(c_handle, u32, VkSubmitInfo^&, u64) -> i32>()).* },
            create_fence: trust { (r_create_fence.^&.cast.<extern "C" fn(c_handle, VkFenceCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_fence: trust { (r_destroy_fence.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            wait_for_fences: trust { (r_wait_for_fences.^&.cast.<extern "C" fn(c_handle, u32, u64^&, u32, u64) -> i32>()).* },
            reset_fences: trust { (r_reset_fences.^&.cast.<extern "C" fn(c_handle, u32, u64^&) -> i32>()).* },
            create_render_pass: trust { (r_create_render_pass.^&.cast.<extern "C" fn(c_handle, VkRenderPassCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_render_pass: trust { (r_destroy_render_pass.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            create_framebuffer: trust { (r_create_framebuffer.^&.cast.<extern "C" fn(c_handle, VkFramebufferCreateInfo^&, c_handle, u64~&) -> i32>()).* },
            destroy_framebuffer: trust { (r_destroy_framebuffer.^&.cast.<extern "C" fn(c_handle, u64, c_handle) -> ()>()).* },
            cmd_begin_render_pass: trust { (r_cmd_begin_render_pass.^&.cast.<extern "C" fn(c_handle, VkRenderPassBeginInfo^&, u32) -> ()>()).* },
            cmd_end_render_pass: trust { (r_cmd_end_render_pass.^&.cast.<extern "C" fn(c_handle) -> ()>()).* },
            cmd_copy_img_to_buf: trust { (r_cmd_copy_img_to_buf.^&.cast.<extern "C" fn(c_handle, u64, u32, u64, u32, VkBufferImageCopy^&) -> ()>()).* },
        });
    }
}

// ============================================================================
// Offscreen Sampleable UI Texture Target (`VkSampleableUiTarget`)
//   Creates a host-owned color target (`COLOR_ATTACHMENT | SAMPLED | TRANSFER_SRC`)
//   with `VkImageView`, linear `CLAMP_TO_EDGE` `VkSampler`, `VkFramebuffer`, and a
//   `VkRenderPass` whose `finalLayout = VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL (5)`
//   so the host's subsequent 3D render pass can sample the live rendered ZUI texture
//   directly in-place with ZERO extra GPU copy!
// ============================================================================

pub struct VkSampleableUiTarget {
    pub ready: bool,
    pub width: u32,
    pub height: u32,
    pub format: u32,
    pub encoding: TargetColorEncoding,
    pub channel_order: TargetChannelOrder,
    pub image: u64,
    pub mem: u64,
    pub view: u64,
    pub sampler: u64,
    pub render_pass: u64,
    pub framebuffer: u64,
}

impl VkSampleableUiTarget {
    pub fn empty() -> VkSampleableUiTarget {
        return VkSampleableUiTarget {
            ready: false,
            width: 0u32,
            height: 0u32,
            format: vk_format_r8g8b8a8_srgb(),
            encoding: TargetColorEncoding.Srgb8,
            channel_order: TargetChannelOrder.Rgba,
            image: 0u64,
            mem: 0u64,
            view: 0u64,
            sampler: 0u64,
            render_pass: 0u64,
            framebuffer: 0u64,
        };
    }

    pub fn has_any_handles(self^) -> bool {
        return self.image != 0u64
            || self.mem != 0u64
            || self.view != 0u64
            || self.sampler != 0u64
            || self.render_pass != 0u64
            || self.framebuffer != 0u64;
    }

    pub fn descriptor_image_info(self^) -> VkDescriptorImageInfo {
        return VkDescriptorImageInfo {
            sampler: self.sampler,
            image_view: self.view,
            image_layout: 5u32, // VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
        };
    }

    pub fn create(
        dt: VkZuiDeviceTable^,
        hdt: VkHostDeviceTable^,
        dev: c_handle,
        mem_props: VkMemoryPropsRaw^,
        width: u32,
        height: u32,
        color_format: u32
    ) -> VkSampleableUiTarget {
        var out = VkSampleableUiTarget.empty();
        let fmt_q = query_offscreen_color_format(color_format);
        if !fmt_q.valid || fmt_q.bytes_per_pixel != 4u32 || width == 0u32 || height == 0u32 || dev == c_null() {
            return out;
        }
        out.width = width;
        out.height = height;
        out.format = color_format;
        out.encoding = fmt_q.encoding;
        out.channel_order = fmt_q.channel_order;

        // 1. VkImage with COLOR_ATTACHMENT (16) | SAMPLED (4) | TRANSFER_SRC (1) = 21
        var ici = VkImageCreateInfo {
            s_type: 14u32,
            p_next: c_null(),
            flags: 0u32,
            image_type: 1u32, // VK_IMAGE_TYPE_2D
            format: color_format,
            extent: VkExtent3D { width: width, height: height, depth: 1u32 },
            mip_levels: 1u32,
            array_layers: 1u32,
            samples: 1u32,
            tiling: 0u32, // OPTIMAL
            usage: 21u32, // COLOR_ATTACHMENT | SAMPLED | TRANSFER_SRC
            sharing_mode: 0u32,
            queue_family_index_count: 0u32,
            p_queue_family_indices: c_null(),
            initial_layout: 0u32, // UNDEFINED
        };
        var rc: i32 = -1;
        trust { rc = (dt.create_image)(dev, ici.^&, c_null(), out.image.~&); }
        if rc != 0 {
            out.destroy(dt, hdt, dev);
            return out;
        }

        // 2. Allocate & bind memory
        var reqs = VkMemoryRequirements { size: 0u64, alignment: 0u64, memory_type_bits: 0u32 };
        trust { (dt.get_img_mem_reqs)(dev, out.image, reqs.~&); }
        var mem_idx = mem_props.find_memory_type(reqs.memory_type_bits, 1u32);
        if mem_idx < 0 { mem_idx = mem_props.find_memory_type(reqs.memory_type_bits, 0u32); }
        if mem_idx < 0 {
            out.destroy(dt, hdt, dev);
            return out;
        }
        var mai = VkMemoryAllocateInfo {
            s_type: 5u32,
            p_next: c_null(),
            allocation_size: reqs.size,
            memory_type_index: u32(mem_idx),
        };
        trust { rc = (dt.alloc_memory)(dev, mai.^&, c_null(), out.mem.~&); }
        if rc != 0 {
            out.destroy(dt, hdt, dev);
            return out;
        }
        trust { rc = (dt.bind_img_mem)(dev, out.image, out.mem, 0u64); }
        if rc != 0 {
            out.destroy(dt, hdt, dev);
            return out;
        }

        // 3. VkImageView
        var ivci = VkImageViewCreateInfo {
            s_type: 15u32,
            p_next: c_null(),
            flags: 0u32,
            image: out.image,
            view_type: 1u32, // 2D
            format: color_format,
            components: VkComponentMapping { r: 0u32, g: 0u32, b: 0u32, a: 0u32 },
            subresource_range: VkImageSubresourceRange {
                aspect_mask: 1u32, // COLOR_BIT
                base_mip_level: 0u32,
                level_count: 1u32,
                base_array_layer: 0u32,
                layer_count: 1u32,
            },
        };
        trust { rc = (dt.create_image_view)(dev, ivci.^&, c_null(), out.view.~&); }
        if rc != 0 {
            out.destroy(dt, hdt, dev);
            return out;
        }

        // 4. VkSampler (LINEAR filtering + CLAMP_TO_EDGE for clean 3D quad sampling)
        var sci = VkSamplerCreateInfo {
            s_type: 31u32, // VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO
            p_next: c_null(),
            flags: 0u32,
            mag_filter: 1u32, // LINEAR
            min_filter: 1u32, // LINEAR
            mipmap_mode: 0u32, // NEAREST
            address_mode_u: 2u32, // CLAMP_TO_EDGE
            address_mode_v: 2u32, // CLAMP_TO_EDGE
            address_mode_w: 2u32, // CLAMP_TO_EDGE
            mip_lod_bias: 0.0f32,
            anisotropy_enable: 0u32,
            max_anisotropy: 1.0f32,
            compare_enable: 0u32,
            compare_op: 0u32,
            min_lod: 0.0f32,
            max_lod: 0.0f32,
            border_color: 0u32,
            unnormalized_coordinates: 0u32,
        };
        trust { rc = (dt.create_sampler)(dev, sci.^&, c_null(), out.sampler.~&); }
        if rc != 0 {
            out.destroy(dt, hdt, dev);
            return out;
        }

        // 5. VkRenderPass finishing directly in VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL (5)
        //    with full FRAGMENT_SHADER <-> COLOR_ATTACHMENT_OUTPUT subpass dependencies.
        var att = VkAttachmentDescription {
            flags: 0u32,
            format: color_format,
            samples: 1u32,
            load_op: 1u32, // CLEAR
            store_op: 0u32, // STORE
            stencil_load_op: 2u32, // DONT_CARE
            stencil_store_op: 1u32, // DONT_CARE
            initial_layout: 0u32, // UNDEFINED
            final_layout: 5u32, // VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL
        };
        var aref = VkAttachmentReference {
            attachment: 0u32,
            layout: 2u32, // VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL
        };
        var subpass = VkSubpassDescription {
            flags: 0u32,
            pipeline_bind_point: 0u32, // GRAPHICS
            input_attachment_count: 0u32,
            p_input_attachments: c_null(),
            color_attachment_count: 1u32,
            p_color_attachments: aref.^&,
            p_resolve_attachments: c_null(),
            p_depth_stencil_attachment: c_null(),
            preserve_attachment_count: 0u32,
            p_preserve_attachments: c_null(),
        };
        var deps: [VkSubpassDependency; 2] = [
            VkSubpassDependency {
                src_subpass: 4294967295u32, // EXTERNAL
                dst_subpass: 0u32,
                src_stage_mask: 128u32,  // FRAGMENT_SHADER
                dst_stage_mask: 1024u32, // COLOR_ATTACHMENT_OUTPUT
                src_access_mask: 32u32,  // SHADER_READ
                dst_access_mask: 256u32, // COLOR_ATTACHMENT_WRITE
                dependency_flags: 0u32,
            },
            VkSubpassDependency {
                src_subpass: 0u32,
                dst_subpass: 4294967295u32, // EXTERNAL
                src_stage_mask: 1024u32, // COLOR_ATTACHMENT_OUTPUT
                dst_stage_mask: 128u32,  // FRAGMENT_SHADER
                src_access_mask: 256u32, // COLOR_ATTACHMENT_WRITE
                dst_access_mask: 32u32,  // SHADER_READ
                dependency_flags: 0u32,
            },
        ];
        var rpci = VkRenderPassCreateInfo {
            s_type: 38u32,
            p_next: c_null(),
            flags: 0u32,
            attachment_count: 1u32,
            p_attachments: att.^&,
            subpass_count: 1u32,
            p_subpasses: subpass.^&,
            dependency_count: 2u32,
            p_dependencies: deps[0].^&,
        };
        trust { rc = (hdt.create_render_pass)(dev, rpci.^&, c_null(), out.render_pass.~&); }
        if rc != 0 {
            out.destroy(dt, hdt, dev);
            return out;
        }

        // 6. VkFramebuffer
        var att_views: [u64; 1] = [out.view];
        var fbci = VkFramebufferCreateInfo {
            s_type: 37u32,
            p_next: c_null(),
            flags: 0u32,
            render_pass: out.render_pass,
            attachment_count: 1u32,
            p_attachments: att_views[0].^&,
            width: width,
            height: height,
            layers: 1u32,
        };
        trust { rc = (hdt.create_framebuffer)(dev, fbci.^&, c_null(), out.framebuffer.~&); }
        if rc != 0 {
            out.destroy(dt, hdt, dev);
            return out;
        }

        out.ready = true;
        return out;
    }

    pub fn begin_render_pass(
        self^,
        hdt: VkHostDeviceTable^,
        cmd_buf: c_handle,
        clear_r: f32,
        clear_g: f32,
        clear_b: f32,
        clear_a: f32
    ) {
        if !self.ready || cmd_buf == c_null() {
            return;
        }
        var clear_val: [f32; 4] = [clear_r, clear_g, clear_b, clear_a];
        var rpbi = VkRenderPassBeginInfo {
            s_type: 43u32,
            p_next: c_null(),
            render_pass: self.render_pass,
            framebuffer: self.framebuffer,
            render_area: VkRect2D {
                offset: VkOffset2D { x: 0, y: 0 },
                extent: VkExtent2D { width: self.width, height: self.height },
            },
            clear_value_count: 1u32,
            p_clear_values: clear_val[0].^&,
        };
        trust { (hdt.cmd_begin_render_pass)(cmd_buf, rpbi.^&, 0u32); }
    }

    pub fn destroy(self~, dt: VkZuiDeviceTable^, hdt: VkHostDeviceTable^, dev: c_handle) {
        if dev != c_null() {
            trust {
                if self.framebuffer != 0u64 { (hdt.destroy_framebuffer)(dev, self.framebuffer, c_null()); }
                if self.render_pass != 0u64 { (hdt.destroy_render_pass)(dev, self.render_pass, c_null()); }
                if self.sampler != 0u64 { (dt.destroy_sampler)(dev, self.sampler, c_null()); }
                if self.view != 0u64 { (dt.destroy_image_view)(dev, self.view, c_null()); }
                if self.image != 0u64 { (dt.destroy_image)(dev, self.image, c_null()); }
                if self.mem != 0u64 { (dt.free_memory)(dev, self.mem, c_null()); }
            }
        }
        self.framebuffer = 0u64;
        self.render_pass = 0u64;
        self.sampler = 0u64;
        self.view = 0u64;
        self.image = 0u64;
        self.mem = 0u64;
        self.ready = false;
    }
}

pub struct VulkanHostHarness {
    pub ready: bool,
    pub width: u32,
    pub height: u32,
    pub color_format: u32,
    pub color_encoding: TargetColorEncoding,
    pub channel_order: TargetChannelOrder,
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
    dt: Option<VkZuiDeviceTable>,
    hdt: Option<VkHostDeviceTable>,
    destroy_instance: Option<extern "C" fn(c_handle, c_handle) -> ()>,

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
        trust {
            if vs_mod != 0u64 { (dt.destroy_shader_module)(dev, vs_mod, c_null()); }
            if fs_mod != 0u64 { (dt.destroy_shader_module)(dev, fs_mod, c_null()); }
        }
        return false;
    }

    // Push constant: mat4 mvp = 64 bytes in VERTEX stage (1)
    var pcr = VkPushConstantRange { stage_flags: 1u32, offset: 0u32, size: 64u32 };
    var plci = VkPipelineLayoutCreateInfo {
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
    var stages: [VkPipelineShaderStageCreateInfo; 2] = [
        VkPipelineShaderStageCreateInfo {
            s_type: 18u32, p_next: c_null(), flags: 0u32, stage: 1u32,
            module: vs_mod, p_name: entry_ptr, p_specialization_info: c_null(),
        },
        VkPipelineShaderStageCreateInfo {
            s_type: 18u32, p_next: c_null(), flags: 0u32, stage: 16u32,
            module: fs_mod, p_name: entry_ptr, p_specialization_info: c_null(),
        },
    ];

    // Per-vertex binding 0: stride = 32B (vec3 pos @ 0 + pad4 + vec4 color @ 16), VK_VERTEX_INPUT_RATE_VERTEX (0)
    var vbind = VkVertexInputBindingDescription { binding: 0u32, stride: 32u32, input_rate: 0u32 };
    var vattrs: [VkVertexInputAttributeDescription; 2] = [
        VkVertexInputAttributeDescription { location: 0u32, binding: 0u32, format: vk_format_r32g32b32_sfloat(), offset: 0u32 },
        VkVertexInputAttributeDescription { location: 1u32, binding: 0u32, format: vk_format_r32g32b32a32_sfloat(), offset: 16u32 },
    ];
    var vi = VkPipelineVertexInputStateCreateInfo {
        s_type: 19u32, p_next: c_null(), flags: 0u32,
        vertex_binding_description_count: 1u32, p_vertex_binding_descriptions: vbind.^&,
        vertex_attribute_description_count: 2u32, p_vertex_attribute_descriptions: vattrs[0].^&,
    };
    var ia = VkPipelineInputAssemblyStateCreateInfo {
        s_type: 20u32, p_next: c_null(), flags: 0u32, topology: 3u32, primitive_restart_enable: 0u32,
    };
    var vp_st = VkPipelineViewportStateCreateInfo {
        s_type: 22u32, p_next: c_null(), flags: 0u32,
        viewport_count: 1u32, p_viewports: c_null(), scissor_count: 1u32, p_scissors: c_null(),
    };
    var rast = VkPipelineRasterizationStateCreateInfo {
        s_type: 23u32, p_next: c_null(), flags: 0u32,
        depth_clamp_enable: 0u32, rasterizer_discard_enable: 0u32,
        polygon_mode: 0u32, cull_mode: 0u32, front_face: 1u32,
        depth_bias_enable: 0u32,
        depth_bias_constant_factor: 0.0f32, depth_bias_clamp: 0.0f32, depth_bias_slope_factor: 0.0f32,
        line_width: 1.0f32,
    };
    var ms = VkPipelineMultisampleStateCreateInfo {
        s_type: 24u32, p_next: c_null(), flags: 0u32,
        rasterization_samples: 1u32, sample_shading_enable: 0u32, min_sample_shading: 0.0f32,
        p_sample_mask: c_null(), alpha_to_coverage_enable: 0u32, alpha_to_one_enable: 0u32,
    };
    var cba = VkPipelineColorBlendAttachmentState {
        blend_enable: 0u32, // opaque 3D geometry
        src_color_blend_factor: 0u32, dst_color_blend_factor: 0u32, color_blend_op: 0u32,
        src_alpha_blend_factor: 0u32, dst_alpha_blend_factor: 0u32, alpha_blend_op: 0u32,
        color_write_mask: 15u32,
    };
    var cb = VkPipelineColorBlendStateCreateInfo {
        s_type: 26u32, p_next: c_null(), flags: 0u32,
        logic_op_enable: 0u32, logic_op: 0u32,
        attachment_count: 1u32, p_attachments: cba.^&,
        blend_constants: [0.0f32, 0.0f32, 0.0f32, 0.0f32],
    };
    var dyn_vals: [u32; 2] = [0u32, 1u32];
    var dyn_st = VkPipelineDynamicStateCreateInfo {
        s_type: 27u32, p_next: c_null(), flags: 0u32,
        dynamic_state_count: 2u32, p_dynamic_states: dyn_vals[0].^&,
    };
    var gpci = VkGraphicsPipelineCreateInfo {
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

fn push_3d_vertex(out: Vec<Host3DVertex>~, x: f32, y: f32, z: f32, r: f32, g: f32, b: f32, a: f32) {
    out.push(Host3DVertex { x: x, y: y, z: z, _pad0: 0.0f32, r: r, g: g, b: b, a: a });
}

fn push_3d_vertex_srgb(out: Vec<Host3DVertex>~, x: f32, y: f32, z: f32, sr: f32, sg: f32, sb: f32, a: f32) {
    let lr = f32(zui_abi.srgb_channel_to_linear(f64(sr)));
    let lg = f32(zui_abi.srgb_channel_to_linear(f64(sg)));
    let lb = f32(zui_abi.srgb_channel_to_linear(f64(sb)));
    out.push(Host3DVertex { x: x, y: y, z: z, _pad0: 0.0f32, r: lr, g: lg, b: lb, a: a });
}

impl VulkanHostHarness {
    pub fn create(width: u32, height: u32, shader_dir: [u8]^) -> VulkanHostHarness {
        return VulkanHostHarness.create_with_format(width, height, shader_dir, vk_format_r8g8b8a8_srgb());
    }

    pub fn create_with_format(width: u32, height: u32, shader_dir: [u8]^, color_format: u32) -> VulkanHostHarness {
        let fmt_info = inspect_offscreen_color_format(color_format);
        let ns_seed = monotonic_now_ns();
        let base_rid = (ns_seed & 281474976710655u64) << 16u64;
        let start_rid = if base_rid != 0u64 { base_rid +% 1u64 } else { 65537u64 };
        var h = VulkanHostHarness {
            ready: false,
            width: width,
            height: height,
            color_format: color_format,
            color_encoding: fmt_info.encoding,
            channel_order: fmt_info.channel_order,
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
            dt: Option.<VkZuiDeviceTable>.None(),
            hdt: Option.<VkHostDeviceTable>.None(),
            destroy_instance: Option.<extern "C" fn(c_handle, c_handle) -> ()>.None(),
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
        if !fmt_info.supported || fmt_info.bytes_per_pixel != 4u32 || width == 0u32 || height == 0u32 {
            return h;
        }
        if !zui_gfx.verify_gpu_instance_abi_layout() { return h; }

        h.vk_lib = vk_dlopen("libvulkan.so.1");
        if h.vk_lib == c_null() { return h; }
        h.p_get_inst_proc = vk_dlsym(h.vk_lib, "vkGetInstanceProcAddr");
        if h.p_get_inst_proc == c_null() { h.destroy(); return h; }

        var r_create_instance = call_get_instance_proc_addr(h.p_get_inst_proc, c_null(), "vkCreateInstance");
        if r_create_instance == c_null() { h.destroy(); return h; }

        let app_name = make_cstr("zui_vulkan_host");
        let eng_name = make_cstr("zui_w2");
        var app_info = VkApplicationInfo {
            s_type: 0u32, // VK_STRUCTURE_TYPE_APPLICATION_INFO
            p_next: c_null(),
            p_application_name: app_name.as_slice()[0].^&,
            application_version: 1u32,
            p_engine_name: eng_name.as_slice()[0].^&,
            engine_version: 1u32,
            api_version: vk_make_api_version(1u32, 3u32, 0u32),
        };
        var ici = VkInstanceCreateInfo {
            s_type: 1u32, // VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO
            p_next: c_null(),
            flags: 0u32,
            p_application_info: app_info.^&,
            enabled_layer_count: 0u32, pp_enabled_layer_names: c_null(),
            enabled_extension_count: 0u32, pp_enabled_extension_names: c_null(),
        };

        var inst_rc: i32 = -1;
        trust {
            let f_ci = (r_create_instance.^&.cast.<extern "C" fn(VkInstanceCreateInfo^&, c_handle, c_handle~&) -> i32>()).*;
            inst_rc = f_ci(ici.^&, c_null(), h.instance.~&);
        }
        if inst_rc != 0 || h.instance == c_null() { h.destroy(); return h; }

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
            h.destroy();
            return h;
        }

        // Enumerate physical devices (up to 16)
        var pd_count: u32 = 0u32;
        trust {
            let f_ep = (r_enum_pd.^&.cast.<extern "C" fn(c_handle, u32~&, c_handle) -> i32>()).*;
            let _ = f_ep(h.instance, pd_count.~&, c_null());
        }
        if pd_count == 0u32 { h.destroy(); return h; }
        if pd_count > 16u32 { pd_count = 16u32; }
        var pds: [c_handle; 16] = [c_null(); 16];
        trust {
            let f_ep2 = (r_enum_pd.^&.cast.<extern "C" fn(c_handle, u32~&, c_handle~&) -> i32>()).*;
            let _ = f_ep2(h.instance, pd_count.~&, pds[0].~&);
        }

        // Pick best physical device (prefer discrete > integrated > virtual > CPU/llvmpipe)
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
        trust {
            let f_pm = (r_pd_mem.^&.cast.<extern "C" fn(c_handle, u64~&) -> ()>()).*;
            f_pm(h.phys_dev, h.mem_props.words[0].~&);
        }

        // Find graphics queue family using strongly-typed `VkQueueFamilyProperties`
        var qf_count: u32 = 0u32;
        trust {
            let f_pq0 = (r_pd_qfp.^&.cast.<extern "C" fn(c_handle, u32~&, c_handle) -> ()>()).*;
            f_pq0(h.phys_dev, qf_count.~&, c_null());
        }
        if qf_count == 0u32 { h.destroy(); return h; }
        if qf_count > 16u32 { qf_count = 16u32; }
        let zero_qfp = VkQueueFamilyProperties {
            queue_flags: 0u32, queue_count: 0u32, timestamp_valid_bits: 0u32,
            min_image_transfer_granularity: VkExtent3D { width: 0u32, height: 0u32, depth: 0u32 },
        };
        var qfps: [VkQueueFamilyProperties; 16] = [zero_qfp; 16];
        trust {
            let f_pq1 = (r_pd_qfp.^&.cast.<extern "C" fn(c_handle, u32~&, VkQueueFamilyProperties~&) -> ()>()).*;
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
        if !found_qf { h.destroy(); return h; }

        // Create VkDevice (owned EXCLUSIVELY by host!)
        var prio: f32 = 1.0f32;
        var dqci = VkDeviceQueueCreateInfo {
            s_type: 2u32, p_next: c_null(), flags: 0u32,
            queue_family_index: h.queue_family, queue_count: 1u32, p_queue_priorities: prio.^&,
        };
        var dci = VkDeviceCreateInfo {
            s_type: 3u32, p_next: c_null(), flags: 0u32,
            queue_create_info_count: 1u32, p_queue_create_infos: dqci.^&,
            enabled_layer_count: 0u32, pp_enabled_layer_names: c_null(),
            enabled_extension_count: 0u32, pp_enabled_extension_names: c_null(),
            p_enabled_features: c_null(),
        };

        var dev_rc: i32 = -1;
        trust {
            let f_cd = (r_create_dev.^&.cast.<extern "C" fn(c_handle, VkDeviceCreateInfo^&, c_handle, c_handle~&) -> i32>()).*;
            dev_rc = f_cd(h.phys_dev, dci.^&, c_null(), h.device.~&);
        }
        if dev_rc != 0 || h.device == c_null() { h.destroy(); return h; }

        // Load strongly-typed device dispatch tables (null-checked once)
        h.dt = VkZuiDeviceTable.load(h.p_get_dev_proc, h.device);
        h.hdt = VkHostDeviceTable.load(h.p_get_dev_proc, h.device);
        let dt = h.dt match {
            Option.Some(t) => { t }
            Option.None() => { h.destroy(); return h; }
        };
        let hdt = h.hdt match {
            Option.Some(t) => { t }
            Option.None() => { h.destroy(); return h; }
        };

        trust { (hdt.get_device_queue)(h.device, h.queue_family, 0u32, h.queue.~&); }

        var rc: i32 = -1;

        // Command pool + command buffer + fence
        var cpci = VkCommandPoolCreateInfo {
            s_type: 39u32, p_next: c_null(), flags: 2u32, // RESET_COMMAND_BUFFER_BIT
            queue_family_index: h.queue_family,
        };
        trust { rc = (hdt.create_cmd_pool)(h.device, cpci.^&, c_null(), h.cmd_pool.~&); }
        if rc != 0 { h.destroy(); return h; }

        var cbai = VkCommandBufferAllocateInfo {
            s_type: 40u32, p_next: c_null(),
            command_pool: h.cmd_pool, level: 0u32, command_buffer_count: 1u32,
        };
        trust { rc = (hdt.alloc_cmd_bufs)(h.device, cbai.^&, h.cmd_buf.~&); }
        if rc != 0 || h.cmd_buf == c_null() { h.destroy(); return h; }

        var fci = VkFenceCreateInfo { s_type: 8u32, p_next: c_null(), flags: 0u32 };
        trust { rc = (hdt.create_fence)(h.device, fci.^&, c_null(), h.fence.~&); }
        if rc != 0 { h.destroy(); return h; }

        // Offscreen RGBA8_UNORM color target image + view + render pass + framebuffer + readback buffer
        var cici = VkImageCreateInfo {
            s_type: 14u32, p_next: c_null(), flags: 0u32,
            image_type: 1u32, format: h.color_format,
            extent: VkExtent3D { width: width, height: height, depth: 1u32 },
            mip_levels: 1u32, array_layers: 1u32, samples: 1u32,
            tiling: 0u32, // OPTIMAL
            usage: 17u32, // COLOR_ATTACHMENT (16) | TRANSFER_SRC (1)
            sharing_mode: 0u32, queue_family_index_count: 0u32, p_queue_family_indices: c_null(),
            initial_layout: 0u32, // UNDEFINED
        };
        trust { rc = (dt.create_image)(h.device, cici.^&, c_null(), h.color_image.~&); }
        if rc != 0 { h.destroy(); return h; }

        var creqs = VkMemoryRequirements { size: 0u64, alignment: 0u64, memory_type_bits: 0u32 };
        trust { (dt.get_img_mem_reqs)(h.device, h.color_image, creqs.~&); }
        var cmem_idx = h.mem_props.find_memory_type(creqs.memory_type_bits, 1u32);
        if cmem_idx < 0 { cmem_idx = h.mem_props.find_memory_type(creqs.memory_type_bits, 0u32); }
        if cmem_idx < 0 { h.destroy(); return h; }
        var cmai = VkMemoryAllocateInfo {
            s_type: 5u32, p_next: c_null(), allocation_size: creqs.size, memory_type_index: u32(cmem_idx),
        };
        trust { rc = (dt.alloc_memory)(h.device, cmai.^&, c_null(), h.color_mem.~&); }
        if rc != 0 { h.destroy(); return h; }
        trust { rc = (dt.bind_img_mem)(h.device, h.color_image, h.color_mem, 0u64); }
        if rc != 0 { h.destroy(); return h; }

        var civci = VkImageViewCreateInfo {
            s_type: 15u32, p_next: c_null(), flags: 0u32,
            image: h.color_image, view_type: 1u32, format: h.color_format,
            components: VkComponentMapping { r: 0u32, g: 0u32, b: 0u32, a: 0u32 },
            subresource_range: VkImageSubresourceRange {
                aspect_mask: 1u32, base_mip_level: 0u32, level_count: 1u32,
                base_array_layer: 0u32, layer_count: 1u32,
            },
        };
        trust { rc = (dt.create_image_view)(h.device, civci.^&, c_null(), h.color_view.~&); }
        if rc != 0 { h.destroy(); return h; }

        // RenderPass: 1 color attachment (CLEAR on load, STORE on store, finalLayout = TRANSFER_SRC_OPTIMAL)
        var att = VkAttachmentDescription {
            flags: 0u32, format: h.color_format, samples: 1u32,
            load_op: 1u32, store_op: 0u32,
            stencil_load_op: 2u32, stencil_store_op: 1u32,
            initial_layout: 0u32, final_layout: 6u32,
        };
        var aref = VkAttachmentReference { attachment: 0u32, layout: 2u32 }; // COLOR_ATTACHMENT_OPTIMAL
        var subpass = VkSubpassDescription {
            flags: 0u32, pipeline_bind_point: 0u32, // GRAPHICS
            input_attachment_count: 0u32, p_input_attachments: c_null(),
            color_attachment_count: 1u32, p_color_attachments: aref.^&,
            p_resolve_attachments: c_null(), p_depth_stencil_attachment: c_null(),
            preserve_attachment_count: 0u32, p_preserve_attachments: c_null(),
        };
        var dep = VkSubpassDependency {
            src_subpass: 0u32, dst_subpass: 4294967295u32, // EXTERNAL
            src_stage_mask: 1024u32, dst_stage_mask: 4096u32, // COLOR_ATTACHMENT_OUTPUT -> TRANSFER
            src_access_mask: 256u32, dst_access_mask: 2048u32, // COLOR_ATTACHMENT_WRITE -> TRANSFER_READ
            dependency_flags: 0u32,
        };
        var rpci = VkRenderPassCreateInfo {
            s_type: 38u32, p_next: c_null(), flags: 0u32,
            attachment_count: 1u32, p_attachments: att.^&,
            subpass_count: 1u32, p_subpasses: subpass.^&,
            dependency_count: 1u32, p_dependencies: dep.^&,
        };
        trust { rc = (hdt.create_render_pass)(h.device, rpci.^&, c_null(), h.render_pass.~&); }
        if rc != 0 { h.destroy(); return h; }

        var cv_arr: [u64; 1] = [h.color_view];
        var fbci = VkFramebufferCreateInfo {
            s_type: 37u32, p_next: c_null(), flags: 0u32,
            render_pass: h.render_pass,
            attachment_count: 1u32, p_attachments: cv_arr[0].^&,
            width: width, height: height, layers: 1u32,
        };
        trust { rc = (hdt.create_framebuffer)(h.device, fbci.^&, c_null(), h.framebuffer.~&); }
        if rc != 0 { h.destroy(); return h; }

        let rb_bytes = u64(width) * u64(height) * u64(fmt_info.bytes_per_pixel);
        h.readback_buf = create_host_visible_buffer(dt^, h.device, h.mem_props^, rb_bytes, 2u32); // TRANSFER_DST
        if h.readback_buf.buf == 0u64 { h.destroy(); return h; }

        // Build host's own 3D scene pipeline & vertex buffer
        let resolved_dir = resolve_shader_dir(shader_dir);
        if !build_host_3d_pipeline(
            dt^, h.device, h.render_pass, resolved_dir.as_slice(),
            h.host_3d_layout~, h.host_3d_pipeline~
        ) {
            h.destroy();
            return h;
        }
        h.host_3d_vbuf = create_host_visible_buffer(dt^, h.device, h.mem_props^, 4096u64, 128u32);
        if h.host_3d_vbuf.buf == 0u64 { h.destroy(); return h; }

        // Populate host 3D scene geometry using typed #[align(16)] 32B `Host3DVertex` structs
        // (vertex colors converted sRGB -> linear light so host_3d_scene.frag outputs linear light):
        //   Vertices 0..6 (2 triangles): Background 3D floor quad + vibrant green/emerald mountain prism
        //   Vertices 6..9 (1 triangle):  Background 3D large emerald/teal triangle across viewport center
        //   Vertices 9..12 (1 triangle): Foreground 3D gold marker drawn AFTER ZUI HUD returns!
        var verts: Vec<Host3DVertex> = Vec.new();
        // Background 3D floor quad (bottom half, rich teal-blue 3D ground)
        push_3d_vertex_srgb(verts~, -0.92f32, 0.25f32, 0.5f32,  0.10f32, 0.45f32, 0.52f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.92f32, 0.25f32, 0.5f32,  0.12f32, 0.52f32, 0.48f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.92f32, 0.90f32, 0.5f32,  0.08f32, 0.30f32, 0.38f32, 1.0f32);
        push_3d_vertex_srgb(verts~, -0.92f32, 0.25f32, 0.5f32,  0.10f32, 0.45f32, 0.52f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.92f32, 0.90f32, 0.5f32,  0.08f32, 0.30f32, 0.38f32, 1.0f32);
        push_3d_vertex_srgb(verts~, -0.92f32, 0.90f32, 0.5f32,  0.08f32, 0.30f32, 0.38f32, 1.0f32);

        // Background 3D hero prism triangle (bright emerald/cyan/amber spanning left-to-right & behind HUD!)
        push_3d_vertex_srgb(verts~,  0.00f32, -0.82f32, 0.3f32,  0.15f32, 0.92f32, 0.45f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.86f32,  0.70f32, 0.3f32,  0.10f32, 0.85f32, 0.55f32, 1.0f32);
        push_3d_vertex_srgb(verts~, -0.86f32,  0.70f32, 0.3f32,  0.20f32, 0.88f32, 0.40f32, 1.0f32);

        // Foreground 3D marker triangle (bright gold sRGB [1.0, 0.84, 0.08] in bottom-right region, drawn AFTER ZUI HUD!)
        push_3d_vertex_srgb(verts~,  0.62f32,  0.18f32, 0.1f32,  1.00f32, 0.84f32, 0.08f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.92f32,  0.86f32, 0.1f32,  1.00f32, 0.84f32, 0.08f32, 1.0f32);
        push_3d_vertex_srgb(verts~,  0.32f32,  0.86f32, 0.1f32,  1.00f32, 0.84f32, 0.08f32, 1.0f32);

        let vsl = verts.as_slice();
        trust {
            let _ = memcpy(h.host_3d_vbuf.mapped, (vsl[0].^&).cast.<u8>(), usize(vsl.len()) * 32usize);
        }

        h.ready = true;
        return h;
    }

    pub fn create_borrowed_zui_renderer(self~, shader_dir: [u8]^) -> ZuiVulkanRenderer {
        return self.create_borrowed_zui_renderer_for_pass(self.render_pass, self.color_format, shader_dir);
    }

    pub fn create_borrowed_zui_renderer_for_pass(
        self~,
        borrowed_render_pass: u64,
        color_format: u32,
        shader_dir: [u8]^
    ) -> ZuiVulkanRenderer {
        let rid = self.next_renderer_id;
        self.next_renderer_id = self.next_renderer_id +% 1u64;
        if self.next_renderer_id == 0u64 {
            self.next_renderer_id = 1u64;
        }
        return ZuiVulkanRenderer.init_borrowed_with_id(
            self.p_get_dev_proc,
            self.device,
            self.mem_props,
            borrowed_render_pass,
            color_format,
            shader_dir,
            rid
        );
    }

    pub fn create_sampleable_ui_target(
        self^,
        width: u32,
        height: u32,
        color_format: u32
    ) -> VkSampleableUiTarget {
        if !self.ready || self.device == c_null() {
            return VkSampleableUiTarget.empty();
        }
        let dt = self.dt match {
            Option.Some(t) => t,
            Option.None() => { return VkSampleableUiTarget.empty(); }
        };
        let hdt = self.hdt match {
            Option.Some(t) => t,
            Option.None() => { return VkSampleableUiTarget.empty(); }
        };
        return VkSampleableUiTarget.create(dt^, hdt^, self.device, self.mem_props^, width, height, color_format);
    }

    pub fn destroy_sampleable_ui_target(self^, target: VkSampleableUiTarget~) {
        if self.device == c_null() {
            return;
        }
        let dt = self.dt match {
            Option.Some(t) => t,
            Option.None() => { return; }
        };
        let hdt = self.hdt match {
            Option.Some(t) => t,
            Option.None() => { return; }
        };
        target.destroy(dt^, hdt^, self.device);
    }

    pub fn begin_prepass_cmd_buf(self~) -> c_handle {
        if !self.ready || !self.begin_cmd() {
            return c_null();
        }
        return self.cmd_buf;
    }

    pub fn end_prepass_cmd_buf(self~) -> bool {
        if !self.ready || self.cmd_buf == c_null() {
            return false;
        }
        let hdt = self.hdt match {
            Option.Some(t) => { t }
            Option.None() => { return false; }
        };
        var rc: i32 = -1;
        trust { rc = (hdt.end_cmd_buf)(self.cmd_buf); }
        return rc == 0;
    }

    pub fn wait_device_idle(self~) -> bool {
        if self.device == c_null() {
            return false;
        }
        let hdt = self.hdt match {
            Option.Some(t) => { t }
            Option.None() => { return false; }
        };
        var rc: i32 = -1;
        trust { rc = (hdt.device_wait_idle)(self.device); }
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
        let hdt = self.hdt match {
            Option.Some(t) => { t }
            Option.None() => { return false; }
        };
        var rc: i32 = -1;
        trust { rc = (hdt.reset_cmd_buf)(self.cmd_buf, 0u32); }
        if rc != 0 { return false; }

        var cbbi = VkCommandBufferBeginInfo {
            s_type: 42u32, p_next: c_null(), flags: 1u32, // ONE_TIME_SUBMIT_BIT
            p_inheritance_info: c_null(),
        };
        trust { rc = (hdt.begin_cmd_buf)(self.cmd_buf, cbbi.^&); }
        return rc == 0;
    }

    fn begin_render_pass(self~, clear_r: f32, clear_g: f32, clear_b: f32, clear_a: f32) {
        let hdt = self.hdt match {
            Option.Some(t) => { t }
            Option.None() => { return; }
        };
        var clear_val: [f32; 4] = [clear_r, clear_g, clear_b, clear_a];
        var rpbi = VkRenderPassBeginInfo {
            s_type: 43u32, p_next: c_null(),
            render_pass: self.render_pass,
            framebuffer: self.framebuffer,
            render_area: VkRect2D {
                offset: VkOffset2D { x: 0, y: 0 },
                extent: VkExtent2D { width: self.width, height: self.height },
            },
            clear_value_count: 1u32,
            p_clear_values: clear_val[0].^&,
        };
        trust { (hdt.cmd_begin_render_pass)(self.cmd_buf, rpbi.^&, 0u32); } // VK_SUBPASS_CONTENTS_INLINE
    }

    fn draw_host_3d_range(self~, first_vertex: u32, vertex_count: u32) {
        let dt = self.dt match {
            Option.Some(t) => { t }
            Option.None() => { return; }
        };
        var vp = VkViewport {
            x: 0.0f32, y: 0.0f32,
            width: f32(self.width), height: f32(self.height),
            min_depth: 0.0f32, max_depth: 1.0f32,
        };
        var sc = VkRect2D {
            offset: VkOffset2D { x: 0, y: 0 },
            extent: VkExtent2D { width: self.width, height: self.height },
        };
        // Identity 4x4 MVP matrix (64B)
        var mvp: [f32; 16] = [
            1.0f32, 0.0f32, 0.0f32, 0.0f32,
            0.0f32, 1.0f32, 0.0f32, 0.0f32,
            0.0f32, 0.0f32, 1.0f32, 0.0f32,
            0.0f32, 0.0f32, 0.0f32, 1.0f32,
        ];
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

    fn end_pass_copy_submit_and_wait(self~, zui: ZuiVulkanRenderer~, lease: GpuFrameLease) -> bool {
        let hdt = self.hdt match {
            Option.Some(t) => { t }
            Option.None() => {
                let _ = zui.on_submit_failed(lease);
                return false;
            }
        };
        // Copy rendered color target (already in TRANSFER_SRC_OPTIMAL from render pass finalLayout) -> host readback buffer
        var region = VkBufferImageCopy {
            buffer_offset: 0u64,
            buffer_row_length: 0u32,
            buffer_image_height: 0u32,
            image_subresource: VkImageSubresourceLayers {
                aspect_mask: 1u32, mip_level: 0u32, base_array_layer: 0u32, layer_count: 1u32,
            },
            image_offset: VkOffset3D { x: 0, y: 0, z: 0 },
            image_extent: VkExtent3D { width: self.width, height: self.height, depth: 1u32 },
        };
        var rc: i32 = -1;
        trust {
            (hdt.cmd_end_render_pass)(self.cmd_buf);
            (hdt.cmd_copy_img_to_buf)(
                self.cmd_buf, self.color_image, 6u32, self.readback_buf.buf, 1u32, region.^&
            );
            rc = (hdt.end_cmd_buf)(self.cmd_buf);
        }
        if rc != 0 {
            let _ = zui.on_submit_failed(lease);
            return false;
        }

        // Reset fence
        var fen: u64 = self.fence;
        trust { rc = (hdt.reset_fences)(self.device, 1u32, fen.^&); }
        if rc != 0 {
            let _ = zui.on_submit_failed(lease);
            return false;
        }

        // Host performs the SINGLE vkQueueSubmit FIRST; ONLY transition slot Reserved -> InFlight on VK_SUCCESS!
        var cb_arr: [c_handle; 1] = [self.cmd_buf];
        var si = VkSubmitInfo {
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

        // Notify ZUI ONLY AFTER vkQueueSubmit succeeds (moves upload slot Reserved -> InFlight)
        if !zui.mark_frame_submitted(lease) {
            let _ = self.handle_wait_for_fences_failure(zui, lease);
            return false;
        }

        // Wait for real GPU fence completion (timeout = 10 seconds)
        trust { rc = (hdt.wait_for_fences)(self.device, 1u32, fen.^&, 1u32, 10000000000u64); }
        if rc != 0 {
            let _ = self.handle_wait_for_fences_failure(zui, lease);
            return false;
        }

        // Notify ZUI AFTER GPU fence completes -> commits PendingUpload glyphs, unlocks staging, & reclaims slot!
        return zui.on_host_fence_completed(lease);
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

    pub fn target_encoding(self^) -> TargetColorEncoding {
        return self.color_encoding;
    }

    pub fn target_channel_order(self^) -> TargetChannelOrder {
        return self.channel_order;
    }

    // Returns untouched raw framebuffer bytes in the target's native channel order & encoding
    // (RGBA for 37/43, BGRA for 44/50; Srgb8 for 43/50, linear UNORM8 for 37/44).
    pub fn readback_raw_pixels(self^) -> Vec<u8> {
        let total = i64(self.width) * i64(self.height) * 4;
        return copy_mapped_to_vec(self.readback_buf.mapped, total);
    }

    pub fn readback_raw_rgba(self^) -> Vec<u8> {
        return self.readback_raw_pixels();
    }

    // Normalizes raw readback channel order to [R, G, B, A] ONCE (swizzles BGRA -> RGBA for 44/50),
    // preserving the target's numeric encoding (sRGB8 for 43/50, linear UNORM8 for 37/44).
    pub fn readback_normalized_rgba(self^) -> Vec<u8> {
        let raw = self.readback_raw_pixels();
        return normalize_target_pixels_to_rgba(raw.as_slice(), self.width, self.height, self.channel_order);
    }

    // Normalizes raw readback to display-ready sRGB8 [R, G, B, A]:
    //   - Swizzles BGRA -> RGBA ONCE for 44/50
    //   - Encodes linear UNORM8 -> sRGB8 ONCE for 37/44; copies sRGB8 verbatim for 43/50.
    pub fn readback_display_srgb_rgba(self^) -> Vec<u8> {
        let raw = self.readback_raw_pixels();
        return convert_rgba_to_display_srgb8_with_order(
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
            self.dt match {
                Option.Some(dt) => {
                    destroy_buffer_alloc(dt^, self.device, self.host_3d_vbuf~);
                    destroy_buffer_alloc(dt^, self.device, self.readback_buf~);
                    trust {
                        if self.host_3d_pipeline != 0u64 { (dt.destroy_pipeline)(self.device, self.host_3d_pipeline, c_null()); }
                        if self.host_3d_layout != 0u64 { (dt.destroy_pipeline_layout)(self.device, self.host_3d_layout, c_null()); }
                        if self.color_view != 0u64 { (dt.destroy_image_view)(self.device, self.color_view, c_null()); }
                        if self.color_image != 0u64 { (dt.destroy_image)(self.device, self.color_image, c_null()); }
                        if self.color_mem != 0u64 { (dt.free_memory)(self.device, self.color_mem, c_null()); }
                    }
                }
                Option.None() => {}
            };
            self.host_3d_pipeline = 0u64;
            self.host_3d_layout = 0u64;
            self.color_view = 0u64;
            self.color_image = 0u64;
            self.color_mem = 0u64;

            self.hdt match {
                Option.Some(hdt) => {
                    trust {
                        if self.framebuffer != 0u64 { (hdt.destroy_framebuffer)(self.device, self.framebuffer, c_null()); }
                        if self.render_pass != 0u64 { (hdt.destroy_render_pass)(self.device, self.render_pass, c_null()); }
                        if self.fence != 0u64 { (hdt.destroy_fence)(self.device, self.fence, c_null()); }
                        if self.cmd_pool != 0u64 { (hdt.destroy_cmd_pool)(self.device, self.cmd_pool, c_null()); }
                        (hdt.destroy_device)(self.device, c_null());
                    }
                }
                Option.None() => {}
            };
            self.framebuffer = 0u64;
            self.render_pass = 0u64;
            self.fence = 0u64;
            self.cmd_pool = 0u64;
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
    let coral = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(242u8, 92u8, 46u8));
    dl.fill_rect(zui_abi.RectF.new(16.0, 16.0, 220.0, 160.0), zui_abi.CornerRadiiF.all(14.0), coral);
    // Crisp border inside clip
    let cream = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(255u8, 240u8, 219u8, 230u8));
    dl.stroke_rect(zui_abi.RectF.new(48.0, 48.0, 124.0, 84.0), zui_abi.CornerRadiiF.all(10.0), 2.5, cream);
    dl.pop_clip();

    // 2. Semi-transparent premultiplied rounded rect over opaque teal card (blended in linear light!):
    //    Teal card: (220, 40, 180, 120), sRGB(0, 166, 184)
    //    Overlapping 50%-alpha magenta/rose: (260, 70, 180, 110), sRGB(240, 61, 122, a=128)
    let teal = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(0u8, 166u8, 184u8));
    dl.fill_rect(zui_abi.RectF.new(220.0, 40.0, 180.0, 120.0), zui_abi.CornerRadiiF.all(12.0), teal);
    let semi_rose = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(240u8, 61u8, 122u8, 128u8));
    dl.fill_rect(zui_abi.RectF.new(260.0, 70.0, 180.0, 110.0), zui_abi.CornerRadiiF.all(14.0), semi_rose);

    // 3. Dark caption pill + real prepared FreeType glyph atlas text ("ZUI VK 1.3 GPU")
    let pill_bg = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(28u8, 41u8, 71u8, 235u8));
    dl.fill_rect(zui_abi.RectF.new(40.0, 200.0, 400.0, 80.0), zui_abi.CornerRadiiF.all(12.0), pill_bg);
    let text_white = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(245u8, 250u8, 255u8));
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
    let amber = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(255u8, 199u8, 51u8));
    dl.append_glyph_run(zui_abi.PointF.new(404.0, 250.0), missing_arr.as_slice(), amber);

    return dl;
}

fn build_mode2_hud_draw_list(fonts: zui_text.FontRegistry~) -> zui_2d.DrawList {
    var dl = zui_2d.DrawList.new();

    // 1. Semi-transparent HUD panel over the 3D emerald scene (leaves left/right/bottom 3D scene visible
    //    AND blends translucently over center-top 3D triangle in linear light!)
    let hud_glass = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(15u8, 23u8, 46u8, 148u8));
    dl.fill_rect(zui_abi.RectF.new(32.0, 24.0, 300.0, 136.0), zui_abi.CornerRadiiF.all(14.0), hud_glass);
    let hud_border = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(82u8, 219u8, 255u8, 217u8));
    dl.stroke_rect(zui_abi.RectF.new(32.0, 24.0, 300.0, 136.0), zui_abi.CornerRadiiF.all(14.0), 2.0, hud_border);

    // 2. Clipped HUD telemetry bar (clip=(48, 114, 150, 26), bar width=260 extends far beyond clip!)
    let bar_track = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(38u8, 51u8, 77u8, 217u8));
    dl.fill_rect(zui_abi.RectF.new(48.0, 114.0, 260.0, 26.0), zui_abi.CornerRadiiF.all(6.0), bar_track);
    dl.push_clip(zui_abi.RectF.new(48.0, 114.0, 150.0, 26.0), zui_abi.CornerRadiiF.zero());
    let bar_fill = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(36u8, 209u8, 245u8, 242u8));
    dl.fill_rect(zui_abi.RectF.new(48.0, 114.0, 260.0, 26.0), zui_abi.CornerRadiiF.all(6.0), bar_fill);
    dl.pop_clip();

    // 3. Prepared FreeType glyph atlas HUD text ("HUD 3D PASS")
    let hud_text = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(250u8, 252u8, 255u8));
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
    return run_standalone_batch_draw_with_format(shader_dir, width, height, vk_format_r8g8b8a8_srgb());
}

pub fn run_standalone_batch_draw_with_format(
    shader_dir: [u8]^,
    width: u32,
    height: u32,
    color_format: u32
) -> GpuRenderResult {
    var host = VulkanHostHarness.create_with_format(width, height, shader_dir, color_format);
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

    // Deep navy clear background in linear light for sRGB(15, 23, 42)
    let bg_r = zui_abi.srgb_u8_to_linear(15u8);
    let bg_g = zui_abi.srgb_u8_to_linear(23u8);
    let bg_b = zui_abi.srgb_u8_to_linear(42u8);
    host.begin_render_pass(bg_r, bg_g, bg_b, 1.0f32);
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

    host.begin_render_pass(bg_r, bg_g, bg_b, 1.0f32);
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
    let raw = host.readback_raw_pixels();
    let rgba = convert_rgba_to_display_srgb8_with_order(
        raw.as_slice(),
        width,
        height,
        host.color_encoding,
        host.channel_order
    );
    let f2_t1 = monotonic_now_ns();

    let out = GpuRenderResult {
        ok: true,
        error_stage: 0,
        width: width,
        height: height,
        target_format: host.color_format,
        target_encoding: host.color_encoding,
        channel_order: host.channel_order,
        adapter: clone_adapter_info(host.adapter^),
        raw_pixels: raw,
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
    return run_borrowed_pass_3d_hud_with_format(shader_dir, width, height, vk_format_r8g8b8a8_srgb());
}

pub fn run_borrowed_pass_3d_hud_with_format(
    shader_dir: [u8]^,
    width: u32,
    height: u32,
    color_format: u32
) -> GpuRenderResult {
    var host = VulkanHostHarness.create_with_format(width, height, shader_dir, color_format);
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

    // Host opens ONE render pass: clear dark 3D sky in linear light for sRGB(18, 24, 48)
    let sky_r = zui_abi.srgb_u8_to_linear(18u8);
    let sky_g = zui_abi.srgb_u8_to_linear(24u8);
    let sky_b = zui_abi.srgb_u8_to_linear(48u8);
    host.begin_render_pass(sky_r, sky_g, sky_b, 1.0f32);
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

    host.begin_render_pass(sky_r, sky_g, sky_b, 1.0f32);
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
    let raw = host.readback_raw_pixels();
    let rgba = convert_rgba_to_display_srgb8_with_order(
        raw.as_slice(),
        width,
        height,
        host.color_encoding,
        host.channel_order
    );
    let f2_t1 = monotonic_now_ns();

    let out = GpuRenderResult {
        ok: true,
        error_stage: 0,
        width: width,
        height: height,
        target_format: host.color_format,
        target_encoding: host.color_encoding,
        channel_order: host.channel_order,
        adapter: clone_adapter_info(host.adapter^),
        raw_pixels: raw,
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

    // 3. Premultiplied linear-light alpha blending proved (v0.6.2 §5.4):
    //    Teal-only pixel at (235, 60): sRGB(0, 166, 184)
    //    Overlap of 50%-alpha rose sRGB(240, 61, 122, a=128) over teal sRGB(0, 166, 184) at (320, 115):
    //    Blended in linear light and encoded once to sRGB8 by VK_FORMAT_R8G8B8A8_SRGB -> matches
    //    `semi_rose.over(teal).to_srgb8_straight()` == (177, 127, 157)!
    let teal_only = sample_pixel(res, 235u32, 60u32);
    if !pixel_near(teal_only, 0u8, 166u8, 184u8, 4) { return 14; }
    let teal_lin = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgb(0u8, 166u8, 184u8));
    let rose_lin = zui_abi.LinearRgba.from_srgb8_straight(zui_abi.Srgb8.rgba(240u8, 61u8, 122u8, 128u8));
    let exp_blend = rose_lin.over(teal_lin).to_srgb8_straight();
    let blended = sample_pixel(res, 320u32, 115u32);
    if !pixel_near(blended, exp_blend.r, exp_blend.g, exp_blend.b, 4) { return 15; }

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

// Normalizes raw 4-byte-per-pixel target bytes into [R, G, B, A] channel order ONCE:
//   - `TargetChannelOrder.Rgba`: preserves [R, G, B, A].
//   - `TargetChannelOrder.Bgra`: swizzles [B, G, R, A] -> [R, G, B, A].
// Numeric channel encoding (Srgb8 vs LinearUnorm8) is preserved untouched.
pub fn normalize_target_pixels_to_rgba(
    raw: [u8]^,
    width: u32,
    height: u32,
    channel_order: TargetChannelOrder
) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    if width == 0u32 || height == 0u32 { return out; }
    let count = i64(width) * i64(height);
    if raw.len() < count * 4 { return out; }
    let _ = out.reserve(count * 4);
    let is_bgra = target_channel_order_eq(channel_order, TargetChannelOrder.Bgra);

    var i: i64 = 0;
    while i < count {
        let at = i * 4;
        if is_bgra {
            out.push(raw[at + 2]);
            out.push(raw[at + 1]);
            out.push(raw[at]);
            out.push(raw[at + 3]);
        } else {
            out.push(raw[at]);
            out.push(raw[at + 1]);
            out.push(raw[at + 2]);
            out.push(raw[at + 3]);
        }
        i += 1;
    }
    return out;
}

// Converts raw framebuffer bytes into display sRGB8 RGBA bytes with explicit encoding & channel order:
//   - `TargetChannelOrder.Bgra`: swaps B <-> R ONCE into [R, G, B, A].
//   - `TargetColorEncoding.Srgb8`: copies sRGB8 RGB without double-encoding!
//   - `TargetColorEncoding.LinearUnorm8`: applies IEC 61966-2-1 linear->sRGB to RGB ONCE (alpha stays linear).
pub fn convert_rgba_to_display_srgb8_with_order(
    raw: [u8]^,
    width: u32,
    height: u32,
    encoding: TargetColorEncoding,
    channel_order: TargetChannelOrder
) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    if width == 0u32 || height == 0u32 { return out; }
    let count = i64(width) * i64(height);
    if raw.len() < count * 4 { return out; }
    let _ = out.reserve(count * 4);
    let already_srgb = target_color_encoding_eq(encoding, TargetColorEncoding.Srgb8);
    let is_bgra = target_channel_order_eq(channel_order, TargetChannelOrder.Bgra);

    var i: i64 = 0;
    while i < count {
        let at = i * 4;
        let r_raw = if is_bgra { raw[at + 2] } else { raw[at] };
        let g_raw = raw[at + 1];
        let b_raw = if is_bgra { raw[at] } else { raw[at + 2] };
        let a_raw = raw[at + 3];
        if already_srgb {
            out.push(r_raw);
            out.push(g_raw);
            out.push(b_raw);
            out.push(a_raw);
        } else {
            out.push(linear_unorm8_to_srgb8_channel(r_raw));
            out.push(linear_unorm8_to_srgb8_channel(g_raw));
            out.push(linear_unorm8_to_srgb8_channel(b_raw));
            out.push(a_raw);
        }
        i += 1;
    }
    return out;
}

pub fn convert_rgba_to_display_srgb8(
    rgba: [u8]^,
    width: u32,
    height: u32,
    encoding: TargetColorEncoding
) -> Vec<u8> {
    return convert_rgba_to_display_srgb8_with_order(
        rgba,
        width,
        height,
        encoding,
        TargetChannelOrder.Rgba
    );
}

// Encodes raw framebuffer bytes as binary P6 PPM (RGB) for display inspection:
//   - `TargetChannelOrder.Bgra`: swaps B <-> R ONCE into RGB order.
//   - `TargetColorEncoding.Srgb8`: writes sRGB8 RGB bytes directly (ZERO double-encoding!).
//   - `TargetColorEncoding.LinearUnorm8`: converts linear UNORM8 -> sRGB8 ONCE via `zui_abi` IEC 61966-2-1.
pub fn encode_display_srgb_ppm_with_order(
    raw: [u8]^,
    width: u32,
    height: u32,
    encoding: TargetColorEncoding,
    channel_order: TargetChannelOrder
) -> Vec<u8> {
    var out: Vec<u8> = Vec.new();
    if width == 0u32 || height == 0u32 { return out; }
    let count = i64(width) * i64(height);
    if raw.len() < count * 4 { return out; }

    let _ = out.reserve(32 + count * 3);
    out.push(80u8); // 'P'
    out.push(54u8); // '6'
    out.push(10u8); // '\n'
    push_decimal_u64(out~, u64(width));
    out.push(32u8);
    push_decimal_u64(out~, u64(height));
    out.push(10u8);
    out.push(50u8); out.push(53u8); out.push(53u8); out.push(10u8); // "255\n"

    let already_srgb = target_color_encoding_eq(encoding, TargetColorEncoding.Srgb8);
    let is_bgra = target_channel_order_eq(channel_order, TargetChannelOrder.Bgra);
    var i: i64 = 0;
    while i < count {
        let at = i * 4;
        let r_raw = if is_bgra { raw[at + 2] } else { raw[at] };
        let g_raw = raw[at + 1];
        let b_raw = if is_bgra { raw[at] } else { raw[at + 2] };
        if already_srgb {
            out.push(r_raw);
            out.push(g_raw);
            out.push(b_raw);
        } else {
            out.push(linear_unorm8_to_srgb8_channel(r_raw));
            out.push(linear_unorm8_to_srgb8_channel(g_raw));
            out.push(linear_unorm8_to_srgb8_channel(b_raw));
        }
        i += 1;
    }
    return out;
}

pub fn encode_display_srgb_ppm(
    rgba: [u8]^,
    width: u32,
    height: u32,
    encoding: TargetColorEncoding
) -> Vec<u8> {
    return encode_display_srgb_ppm_with_order(
        rgba,
        width,
        height,
        encoding,
        TargetChannelOrder.Rgba
    );
}

pub fn write_display_ppm(
    raw: [u8]^,
    width: u32,
    height: u32,
    encoding: TargetColorEncoding,
    channel_order: TargetChannelOrder,
    path: [u8]^
) -> bool {
    let ppm = encode_display_srgb_ppm_with_order(raw, width, height, encoding, channel_order);
    if ppm.len() == 0 { return false; }
    return fs.write_bytes(path, ppm.as_slice()) match {
        .ok(_) => { true }
        .err(_) => { false }
    };
}

pub fn write_result_ppm(res: GpuRenderResult^, path: [u8]^) -> bool {
    if !res.ok || res.width == 0u32 || res.height == 0u32 { return false; }
    return write_display_ppm(
        res.raw_pixels.as_slice(),
        res.width,
        res.height,
        res.target_encoding,
        res.channel_order,
        path
    );
}
