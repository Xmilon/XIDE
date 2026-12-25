#version 450
#extension GL_EXT_samplerless_texture_functions : require
// All drawing of the interface. An instance has a shape (coverage), a paint
// (colour) and a chain of clips. The parameter layouts are written by
// scene.rs. Colours are blended sRGB-encoded and premultiplied, and the
// image sampling follows ThorVG's, so that frames look like the CPU's.
layout(set = 0, binding = 0, std430) readonly buffer Params { vec4 p[]; };
layout(set = 0, binding = 0, std430) readonly buffer ParamBits { uvec4 bits[]; };
layout(set = 0, binding = 1) uniform texture2DArray atlas;
layout(set = 1, binding = 0) uniform texture2D tex;
layout(set = 2, binding = 0) uniform texture2D backdrop;
layout(location = 0) flat in vec4 vColor;
layout(location = 1) flat in uvec3 vRefs;
layout(location = 2) flat in ivec2 vMask;
layout(location = 0) out vec4 outColor;

const float PI = 3.14159265358979;

// Area of a pixel inside a half plane; d is the pixel centre's distance
// outside of the edge, n the edge's normal.
float halfPlane(float d, vec2 n) {
    n = abs(n);
    float a = max(n.x, n.y), b = min(n.x, n.y), s = -d;
    float reach = (a + b) * 0.5;
    if (s >= reach) return 1.0;
    if (s <= -reach) return 0.0;
    if (abs(s) <= (a - b) * 0.5) return 0.5 + s / a;
    float c = reach - abs(s), t = c * c / (2.0 * a * b);
    return s > 0.0 ? 1.0 - t : t;
}

float box(vec2 px, vec4 r) {
    vec2 o = max(min(r.zw, px + 0.5) - max(r.xy, px - 0.5), 0.0);
    return o.x * o.y;
}

// Distance and normal to a corner curve: the cubic from (0, r.y) to (r.x, 0)
// whose handles end k·r before the corner (r.x, r.y).
vec3 corner(vec2 q, vec2 r, float k) {
    vec2 p0 = vec2(0.0, r.y), c1 = vec2(r.x * (1.0 - k), r.y), c2 = vec2(r.x, r.y * (1.0 - k)), p3 = vec2(r.x, 0.0);
    vec2 c = 3.0 * (c1 - p0), b = 3.0 * (c2 - c1) - c, a = p3 - p0 - c - b;
    vec2 m = max(q, vec2(1e-4)) / r;
    float t = atan(m.x, m.y) / (PI * 0.5);
    vec2 P, D;
    for (int i = 0; i < 6; i++) {
        P = ((a * t + b) * t + c) * t + p0;
        D = (3.0 * a * t + 2.0 * b) * t + c;
        float dd = dot(D, D), g = dd + dot(P - q, 6.0 * a * t + 2.0 * b);
        t = clamp(t - dot(P - q, D) / (g > 0.1 * dd ? g : dd), 0.0, 1.0);
    }
    P = ((a * t + b) * t + c) * t + p0;
    D = (3.0 * a * t + 2.0 * b) * t + c;
    vec2 n = normalize(vec2(-D.y, D.x));
    return vec3(dot(q - P, n), n);
}

// Coverage of the rounded rectangle at p[i] grown by o.
// p[i] rectangle, p[i+1] and p[i+2] corner extents in x and y (clockwise from
// the top left), p[i+3] handle factor k and half the stroke width.
float grown(vec2 px, uint i, float o) {
    vec4 r = p[i];
    float base = box(px, r + vec4(-o, -o, o, o));
    if (base == 0.0) return 0.0;
    bvec2 far = greaterThan(px, (r.xy + r.zw) * 0.5);
    int c = far.y ? (far.x ? 2 : 3) : (far.x ? 1 : 0);
    vec2 e = vec2(p[i + 1][c], p[i + 2][c]);
    if (e.x <= 0.0 || e.y <= 0.0) return base;
    vec2 q = vec2(far.x ? px.x - r.z + e.x : r.x + e.x - px.x, far.y ? px.y - r.w + e.y : r.y + e.y - px.y);
    if (q.x <= 0.0 || q.y <= 0.0) return base;
    if (q.x / e.x + q.y / e.y < 1.0 - (1.0 + max(-o, 0.0)) * (1.0 / e.x + 1.0 / e.y)) return base;
    float k = p[i + 3].x, d = corner(q, e, k).x - o;
    if (d > 1.0) return 0.0;
    if (d < -1.0) return base;
    float sum = 0.0;
    for (int s = 0; s < 4; s++) {
        vec3 v = corner(q + vec2((s & 1) != 0 ? 0.25 : -0.25, (s & 2) != 0 ? 0.25 : -0.25), e, k);
        sum += halfPlane((v.x - o) * 2.0, v.yz);
    }
    return min(base, sum * 0.25);
}

float roundedRect(vec2 px, uint i) {
    float w = p[i + 3].y;
    return w > 0.0 ? grown(px, i, w) - grown(px, i, -w) : grown(px, i, 0.0);
}

// p[i] the end points, p[i+1] half the width and whether the caps are round.
float line(vec2 px, uint i) {
    vec2 a = p[i].xy, b = p[i].zw, mid = (a + b) * 0.5;
    float len = distance(a, b), w = p[i + 1].x;
    vec2 u = (b - a) / len, v = vec2(-u.y, u.x);
    float x = dot(px - mid, u), y = dot(px - mid, v), h = len * 0.5;
    if (p[i + 1].y != 0.0 && abs(x) > h) {
        vec2 e = px - (x > 0.0 ? b : a);
        float l = length(e);
        return l < 1e-3 ? min(1.0, 2.0 * w) : halfPlane(l - w, e / l);
    }
    float across = halfPlane(y - w, v) - halfPlane(y + w, v);
    return p[i + 1].y != 0.0 ? across : across * (halfPlane(x - h, u) - halfPlane(x + h, u));
}

vec4 premultiplied(vec4 c) { return vec4(c.rgb * c.a, c.a); }

// p[i] type, spread, stop count, angle offset; p[i+1], p[i+2] geometry; stops.
vec4 gradient(vec2 px, uint i) {
    vec4 h = p[i], m0 = p[i + 1], m1 = p[i + 2];
    vec2 l = vec2(dot(m0.xyz, vec3(px, 1.0)), dot(m1.xyz, vec3(px, 1.0)));
    float t = h.x == 0.0 ? l.x : h.x == 1.0 ? (length(l) - m0.w) * m1.w : fract(atan(l.y, l.x) / (2.0 * PI) + h.w);
    if (h.y == 1.0) t = fract(t);
    if (h.y == 2.0) { t = mod(t, 2.0); if (t > 1.0) t = 2.0 - t; }
    uint n = uint(h.z), s = i + 3;
    vec4 c = unpackUnorm4x8(bits[s].y);
    if (t <= p[s].x) return premultiplied(c);
    for (uint j = 1; j < n; j++) {
        vec4 d = unpackUnorm4x8(bits[s + j].y);
        if (t < p[s + j].x) return premultiplied(mix(c, d, (t - p[s + j - 1].x) / (p[s + j].x - p[s + j - 1].x)));
        c = d;
    }
    return premultiplied(c);
}

vec4 bilinear(vec2 s, ivec2 size) {
    s = max(s, 0.0);
    ivec2 a = min(ivec2(s), size - 1), b = min(a + 1, size - 1);
    vec2 f = s - vec2(a);
    return mix(mix(texelFetch(tex, a, 0), texelFetch(tex, ivec2(b.x, a.y), 0), f.x),
               mix(texelFetch(tex, ivec2(a.x, b.y), 0), texelFetch(tex, b, 0), f.x), f.y);
}

// p[i], p[i+1] rows of the pixel → texel matrix with the size in w;
// p[i+2] mode (0 whole pixels, 1 nearest, 2 bilinear, 3 shrunk, 4 rotated),
// sample radius, invert.
vec4 image(vec2 px, uint i) {
    vec4 m = p[i + 2];
    ivec2 size = ivec2(p[i].w, p[i + 1].w);
    if (m.x == 0.0) {
        vec4 c = texelFetch(tex, ivec2(floor(px)) + ivec2(p[i].z, p[i + 1].z), 0);
        return m.z != 0.0 ? vec4(1.0 - c.a) : c;
    }
    if (m.x == 4.0) {
        vec2 s = vec2(dot(p[i].xyz, vec3(px, 1.0)), dot(p[i + 1].xyz, vec3(px, 1.0)));
        vec2 e = min(s, vec2(size) - s) / vec2(length(p[i].xy), length(p[i + 1].xy));
        return bilinear(s - 0.5, size) * clamp(e.x + 0.5, 0.0, 1.0) * clamp(e.y + 0.5, 0.0, 1.0);
    }
    px = floor(px);
    vec2 s = vec2(dot(p[i].xyz, vec3(px, 1.0)), dot(p[i + 1].xyz, vec3(px, 1.0))) - 0.49;
    if (any(lessThanEqual(s, vec2(-0.5))) || any(greaterThanEqual(floor(s + 0.5), vec2(size)))) return vec4(0.0);
    if (m.x == 1.0) return texelFetch(tex, ivec2(max(s, 0.0)), 0);
    if (m.x == 2.0) return bilinear(s, size);
    int n = int(m.y), inc = n / 2 + 1;
    ivec2 c = ivec2(int(s.x), int(roundEven(s.y))), lo = max(c - n, 0), hi = min(c + n, size);
    vec4 sum = vec4(0.0);
    float count = 0.0;
    for (int y = lo.y; y < hi.y; y += inc)
        for (int x = lo.x; x < hi.x; x += inc) { sum += texelFetch(tex, ivec2(x, y), 0); count += 1.0; }
    return sum / max(count, 1.0);
}

// One direction of a blur. p[i] texel offset and direction, p[i+1] the source
// texels, p[i+2] weight count and whether to tint; then the weights.
vec4 blur(vec2 px, uint i) {
    ivec2 at = ivec2(floor(px)) + ivec2(p[i].xy), dir = ivec2(p[i].zw), lo = ivec2(p[i + 1].xy), hi = ivec2(p[i + 1].zw);
    int n = int(p[i + 2].x), reach = n / 2;
    vec4 sum = vec4(0.0);
    for (int j = 0; j < n; j++) {
        ivec2 s = at + dir * (j - reach);
        if (all(greaterThanEqual(s, lo)) && all(lessThan(s, hi))) sum += texelFetch(tex, s, 0) * p[i + 3 + j / 4][j % 4];
    }
    return p[i + 2].y != 0.0 ? premultiplied(vec4(vColor.rgb, vColor.a * sum.a)) : sum * vColor.a;
}

float lum(vec3 c) { return dot(c, vec3(0.2125, 0.7154, 0.0721)); }
vec3 setLum(vec3 c, float l) {
    c += l - lum(c);
    float n = min(c.r, min(c.g, c.b)), x = max(c.r, max(c.g, c.b));
    if (n < 0.0) c = l + (c - l) * l / (l - n);
    if (x > 1.0) c = l + (c - l) * (1.0 - l) / (x - l);
    return c;
}
float sat(vec3 c) { return max(c.r, max(c.g, c.b)) - min(c.r, min(c.g, c.b)); }
vec3 setSat(vec3 c, float s) {
    float n = min(c.r, min(c.g, c.b)), x = max(c.r, max(c.g, c.b));
    return x > n ? (c - n) * s / (x - n) : vec3(0.0);
}
vec3 hardLight(vec3 s, vec3 d) { return mix(2.0 * s * d, 1.0 - 2.0 * (1.0 - s) * (1.0 - d), greaterThanEqual(s, vec3(0.5))); }

// The modes in RenderBlendMode's order (GPUCompositor.swift).
vec3 blendColors(int mode, vec3 s, vec3 d) {
    switch (mode) {
    case 1: return s * d;
    case 2: return s + d - s * d;
    case 3: return hardLight(d, s);
    case 4: return min(s, d);
    case 5: return max(s, d);
    case 6: return mix(min(d / max(1.0 - s, 1e-5), 1.0), vec3(0.0), equal(d, vec3(0.0)));
    case 7: return mix(1.0 - min((1.0 - d) / max(s, 1e-5), 1.0), vec3(1.0), equal(d, vec3(1.0)));
    case 8: {
        vec3 r = mix(sqrt(d), ((16.0 * d - 12.0) * d + 4.0) * d, lessThanEqual(d, vec3(0.25)));
        return mix(d + (2.0 * s - 1.0) * (r - d), d - (1.0 - 2.0 * s) * d * (1.0 - d), lessThanEqual(s, vec3(0.5)));
    }
    case 9: return hardLight(s, d);
    case 10: return abs(s - d);
    case 11: return s + d - 2.0 * s * d;
    case 12: return setLum(setSat(s, sat(d)), lum(d));
    case 13: return setLum(setSat(d, sat(s)), lum(d));
    case 14: return setLum(s, lum(d));
    case 15: return setLum(d, lum(s));
    case 16: return min(s + d, 1.0);
    }
    return s;
}

float clips(vec2 px) {
    float cov = 1.0;
    for (uint c = vRefs.z; c != 0u && cov > 0.0;) {
        vec4 h = p[c]; // type, next, inverse
        float v;
        if (h.x == 0.0) {
            v = roundedRect(px, c + 1);
        } else {
            vec4 r = p[c + 1], u = p[c + 2];
            v = all(greaterThan(px, r.xy)) && all(lessThan(px, r.zw))
                ? texelFetch(atlas, ivec3(ivec2(px - r.xy) + ivec2(u.xy), int(u.z)), 0).r : 0.0;
        }
        cov *= h.z != 0.0 ? 1.0 - v : v;
        c = uint(h.y);
    }
    return cov;
}

void main() {
    vec2 px = gl_FragCoord.xy;
    uint kind = vRefs.x, i = vRefs.y;
    float cov = clips(px);
    switch (kind & 15u) {
    case 1u: cov *= box(px, p[i]); i += 1; break;
    case 2u: cov *= roundedRect(px, i); i += 4; break;
    case 3u: cov *= line(px, i); i += 2; break;
    case 4u: cov *= texelFetch(atlas, ivec3(ivec2(floor(px)) + vMask, int(kind >> 8)), 0).r; break;
    }
    switch ((kind >> 4) & 15u) {
    case 0u: outColor = premultiplied(vColor) * cov; break;
    case 1u: outColor = gradient(px, i) * (vColor.a * cov); break;
    case 2u: outColor = image(px, i) * (vColor.a * cov); break;
    case 3u: outColor = blur(px, i) * cov; break;
    case 4u: {
        vec4 s = texelFetch(tex, ivec2(floor(px)) + ivec2(p[i].xy), 0), d = texelFetch(backdrop, ivec2(px), 0);
        vec3 sc = s.a > 0.0 ? min(s.rgb / s.a, 1.0) : vec3(0.0), dc = d.a > 0.0 ? min(d.rgb / d.a, 1.0) : vec3(0.0);
        vec3 b = mix(sc, blendColors(int(p[i].z), sc, dc), d.a);
        outColor = mix(d, vec4(b, 1.0), s.a * vColor.a * cov);
        break;
    }
    }
}
