#version 450

// World-Space 3D UI Panel & Occluder Scene Fragment Shader.
// Supports both:
//   - Mode A (pc.mode_params.x > 0.5): samples live ZUI sRGB UI texture (`sampler2D` performs
//     hardware sRGB->linear decode; linear output written to sRGB 3D target with single hardware encode).
//   - Mode B (pc.mode_params.x <= 0.5): outputs linear-light solid/shaded 3D geometry color
//     (foreground occluder pillar, floor plane, etc.) with hardware D32_SFLOAT depth testing.

layout(set = 0, binding = 0) uniform sampler2D u_ui_panel_tex;

layout(push_constant) uniform WorldPanelPushConstants {
    mat4 mvp;
    vec4 mode_params;
} pc;

layout(location = 0) in vec4 v_color;
layout(location = 1) in vec2 v_uv;

layout(location = 0) out vec4 out_color;

void main() {
    if (pc.mode_params.x > 0.5) {
        vec4 texel = texture(u_ui_panel_tex, v_uv);
        out_color = vec4(texel.rgb * v_color.rgb, texel.a * v_color.a);
    } else {
        out_color = v_color;
    }
}
