#version 450

// World-Space 3D UI Panel & Occluder Scene Vertex Shader.
// Vertex layout (48B stride, #[align(16)]):
//   location 0 (offset  0, 12B): vec3 in_pos   (3D world position) + 4B pad
//   location 1 (offset 16, 16B): vec4 in_color (linear-light RGBA color or texture tint)
//   location 2 (offset 32,  8B): vec2 in_uv    (UI panel texture UV: u in [0,1], v in [0,1] top-down) + 8B pad

layout(location = 0) in vec3 in_pos;
layout(location = 1) in vec4 in_color;
layout(location = 2) in vec2 in_uv;

layout(push_constant) uniform WorldPanelPushConstants {
    mat4 mvp;         // 64B (offset 0..64): column-major Vulkan view_proj * model
    vec4 mode_params; // 16B (offset 64..80): x = use_texture (1.0 = sample live UI texture, 0.0 = solid 3D geometry)
} pc;

layout(location = 0) out vec4 v_color;
layout(location = 1) out vec2 v_uv;

void main() {
    gl_Position = pc.mvp * vec4(in_pos, 1.0);
    v_color = in_color;
    v_uv = in_uv;
}
