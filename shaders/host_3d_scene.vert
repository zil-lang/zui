#version 450

// External 3D Host Scene Vertex Shader (used BEFORE and AFTER ZUI borrowed-pass HUD).
// Vertex layout (32B stride):
//   location 0 (offset  0, 12B): vec3 in_pos   (3D clip/model position)
//   location 1 (offset 16, 16B): vec4 in_color (vertex RGBA color)

layout(location = 0) in vec3 in_pos;
layout(location = 1) in vec4 in_color;

layout(push_constant) uniform HostPushConstants {
    mat4 mvp;
} pc;

layout(location = 0) out vec4 v_color;

void main() {
    gl_Position = pc.mvp * vec4(in_pos, 1.0);
    v_color = in_color;
}
