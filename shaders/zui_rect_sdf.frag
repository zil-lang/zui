#version 450

// ZUI Rounded-Rectangle SDF Fragment Shader (premultiplied alpha output).
// Pairs with VkPipelineColorBlendAttachmentState:
//   srcColorBlendFactor = VK_BLEND_FACTOR_ONE
//   dstColorBlendFactor = VK_BLEND_FACTOR_ONE_MINUS_SRC_ALPHA

layout(location = 0) in vec2 v_local_pos;
layout(location = 1) in vec2 v_half_size;
layout(location = 2) in vec4 v_radii;
layout(location = 3) in vec4 v_color;
layout(location = 4) in float v_stroke_width;
layout(location = 5) flat in uint v_flags;

layout(location = 0) out vec4 out_color;

void main() {
    // Vulkan Y-down coordinates: y < 0 is top, y >= 0 is bottom.
    // v_radii = (tl, tr, br, bl).
    float r = (v_local_pos.x < 0.0)
        ? ((v_local_pos.y < 0.0) ? v_radii.x : v_radii.w)
        : ((v_local_pos.y < 0.0) ? v_radii.y : v_radii.z);
    r = clamp(r, 0.0, min(v_half_size.x, v_half_size.y));

    vec2 q = abs(v_local_pos) - (v_half_size - vec2(r));
    float dist = length(max(q, vec2(0.0))) + min(max(q.x, q.y), 0.0) - r;

    float aa = 0.75;
    float cov = 0.0;
    if (v_stroke_width > 0.0) {
        float inner = dist + v_stroke_width;
        float outer_cov = clamp(0.5 - dist / aa, 0.0, 1.0);
        float inner_cov = clamp(0.5 - inner / aa, 0.0, 1.0);
        cov = max(outer_cov - inner_cov, 0.0);
    } else {
        cov = clamp(0.5 - dist / aa, 0.0, 1.0);
    }

    if (cov <= 0.0005) {
        discard;
    }

    // Input v_color is already premultiplied RGBA; scale all 4 channels by AA coverage.
    out_color = v_color * cov;
}
