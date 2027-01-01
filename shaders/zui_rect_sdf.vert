#version 450

// ZUI Rounded-Rectangle SDF Instanced Vertex Shader (RectInstanceV1, 64B stride).
// Matches `zui_gfx.manifest_rect_sdf()` EXACTLY:
//   location 0 (offset  0, 16B): vec4  bounds       (x, y, w, h in physical px)
//   location 1 (offset 16, 16B): vec4  radii        (tl, tr, br, bl in physical px)
//   location 2 (offset 32, 16B): vec4  color        (premultiplied RGBA)
//   location 3 (offset 48,  4B): float stroke_width (0 = filled, >0 = stroke px)
//   location 4 (offset 52,  4B): uint  flags        (reserved / style flags)

layout(location = 0) in vec4 in_bounds;
layout(location = 1) in vec4 in_radii;
layout(location = 2) in vec4 in_color;
layout(location = 3) in float in_stroke_width;
layout(location = 4) in uint in_flags;

layout(push_constant) uniform PushConstants {
    vec2 viewport_px;
    vec2 _pad;
} pc;

layout(location = 0) out vec2 v_local_pos;
layout(location = 1) out vec2 v_half_size;
layout(location = 2) out vec4 v_radii;
layout(location = 3) out vec4 v_color;
layout(location = 4) out float v_stroke_width;
layout(location = 5) flat out uint v_flags;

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
    vec2 size = max(in_bounds.zw, vec2(0.0));
    vec2 pos_px = in_bounds.xy + corner * size;
    vec2 ndc = (pos_px / max(pc.viewport_px, vec2(1.0))) * 2.0 - 1.0;
    gl_Position = vec4(ndc, 0.0, 1.0);

    v_half_size = size * 0.5;
    v_local_pos = (corner - vec2(0.5)) * size;
    v_radii = in_radii;
    v_color = in_color;
    v_stroke_width = in_stroke_width;
    v_flags = in_flags;
}
