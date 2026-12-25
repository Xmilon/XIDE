#version 450
// One quad per instance; everything else is decided per pixel (ui.frag).
layout(push_constant) uniform Push { vec2 size; };
layout(location = 0) in ivec4 rect;
layout(location = 1) in uvec2 uv;
layout(location = 2) in vec4 color;
layout(location = 3) in uvec3 refs; // kind, param, clip
layout(location = 0) flat out vec4 vColor;
layout(location = 1) flat out uvec3 vRefs;
layout(location = 2) flat out ivec2 vMask; // atlas texel = pixel + vMask

void main() {
    ivec2 p = ivec2((gl_VertexIndex & 1) != 0 ? rect.z : rect.x, (gl_VertexIndex & 2) != 0 ? rect.w : rect.y);
    vColor = color;
    vRefs = refs;
    vMask = ivec2(uv) - rect.xy;
    gl_Position = vec4(vec2(p) / size * 2.0 - 1.0, 0.0, 1.0);
}
