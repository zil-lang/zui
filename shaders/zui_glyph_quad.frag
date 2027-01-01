#version 450

// ZUI Prepared Glyph Atlas Quad Fragment Shader (R8_UNORM coverage atlas sampling).
// Samples pre-uploaded glyph coverage and modulates premultiplied v_color.
// If atlas_page == 0xFFFFFFFFu, renders an explicit degraded missing-glyph fallback frame
// without ever performing an illegal in-pass atlas upload.

layout(set = 0, binding = 0) uniform sampler2D u_glyph_atlas;

layout(location = 0) in vec2 v_uv;
layout(location = 1) in vec4 v_color;
layout(location = 2) flat in uint v_atlas_page;
layout(location = 3) flat in uint v_flags;

layout(location = 0) out vec4 out_color;

void main() {
    float cov = 0.0;
    if (v_atlas_page == 0xFFFFFFFFu || (v_flags & 1u) != 0u) {
        vec2 edge = min(v_uv, vec2(1.0) - v_uv);
        float border = min(edge.x, edge.y);
        cov = (border < 0.22) ? 0.95 : 0.20;
    } else {
        cov = texture(u_glyph_atlas, v_uv).r;
    }

    if (cov <= 0.002) {
        discard;
    }

    out_color = v_color * cov;
}
