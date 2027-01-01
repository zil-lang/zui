#version 450

// ZUI Prepared Glyph Atlas Quad Instanced Vertex Shader (GlyphInstanceV1, 64B stride).
// Matches `zui_gfx.manifest_glyph_quad()` EXACTLY:
//   location 0 (offset  0, 16B): vec4 dst_rect   (x, y, w, h in physical px)
//   location 1 (offset 16, 16B): vec4 uv_rect    (u0, v0, u1, v1 in atlas UV)
//   location 2 (offset 32, 16B): vec4 color      (premultiplied tint RGBA)
//   location 3 (offset 48,  4B): uint atlas_page (atlas page index; 0xFFFFFFFFu = degraded fallback)
//   location 4 (offset 52,  4B): uint flags      (bit 0 = degraded fallback box)

layout(location = 0) in vec4 in_dst_rect;
layout(location = 1) in vec4 in_uv_rect;
layout(location = 2) in vec4 in_color;
layout(location = 3) in uint in_atlas_page;
layout(location = 4) in uint in_flags;

layout(push_constant) uniform PushConstants {
    vec2 viewport_px;
    vec2 _pad;
} pc;

layout(location = 0) out vec2 v_uv;
layout(location = 1) out vec4 v_color;
layout(location = 2) flat out uint v_atlas_page;
layout(location = 3) flat out uint v_flags;

const vec2 QUAD_CORNERS[6] = vec2[6](
    vec2(0.0, 0.0),
    vec2(1.0, 0.0),
    vec2(1.0, 1.0),
    vec2(0.0, 0.0),
    vec2(1.0, 1.0),
    vec2(0.0, 1.0)
);

void main() {
    vec2 corner = QUAD_CORNERS[gl_VertexIndex % 6];
    vec2 pos_px = in_dst_rect.xy + corner * max(in_dst_rect.zw, vec2(0.0));
    vec2 ndc = (pos_px / max(pc.viewport_px, vec2(1.0))) * 2.0 - 1.0;
    gl_Position = vec4(ndc, 0.0, 1.0);

    v_uv = mix(in_uv_rect.xy, in_uv_rect.zw, corner);
    v_color = in_color;
    v_atlas_page = in_atlas_page;
    v_flags = in_flags;
}
