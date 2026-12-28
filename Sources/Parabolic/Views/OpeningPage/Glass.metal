// The opening page's glass parabola and the ball at its focus, traced per pixel.
// Object space is in focal lengths with the focus at the origin, so the inner face is y = x²/4 - 1. World
// space is the same after the glass is turned to the viewer. It is lit and colored in teal; `turn` in the
// last pass takes that to the theme's accent.
#include <metal_stdlib>
using namespace metal;

// Matches GlassUniforms in GlassRenderer.swift.
struct GlassUniforms {
    float2 size, focus, ball, stretch, jitter, arms;
    float scale, light, ballOn;
    uint isDark;
};
// Matches GlassFrame.
struct GlassFrame { float3x3 toObj, toWorld, turn; float3 wall; };

constant float3 LAMP = float3(-0.50, 0.72, 0.62);
// The wall behind the glass, and half the width of the square of it that the caustic covers.
constant float WALL_Z = -1.60;
constant float CAUSTIC_REACH = 5.2;
constant float BALL_RADIUS = 0.30;
constant float IOR = 1.47;

struct Surface { float d; float3 n; float t; };

static Surface glassSurface(float3 p, constant GlassUniforms &u) {
    p.y += 1;
    float P = 8 - 4 * p.y, Q = -8 * p.x, D = Q * Q * 0.25 + P * P * P / 27, t;
    if (D > 0) {
        float w = pow(abs(Q) * 0.5 + sqrt(D), 1.0 / 3.0);
        t = (w - P / (3 * max(w, 1e-4))) * (p.x < 0 ? -1.0 : 1.0);
    } else {
        float r = sqrt(-P / 3);
        t = 2 * r * cos(acos(clamp(abs(Q) * 0.5 / (r * r * r), -1.0, 1.0)) / 3) * (p.x < 0 ? -1.0 : 1.0);
    }
    t = clamp(t, u.arms.x, u.arms.y);
    float s = mix(1.0, 0.72, smoothstep(0.0, 4.2, abs(t - 0.2)));
    float3 R = float3(0.36, 0.36, 0.46) * s;
    float2 T = normalize(float2(1, t * 0.5)), N = float2(-T.y, T.x);
    float2 q = p.xy - float2(t, t * t * 0.25);
    float3 c = float3(dot(q, T), dot(q, N) + R.y, p.z), e = c / R, g = e / R;
    float k = length(e);
    Surface o;
    o.t = t;
    o.d = k * (k - 1) / max(length(g), 1e-4);
    g = normalize(g + float3(0, 1e-6, 0));
    o.n = float3(T * g.x + N * g.y, g.z);
    return o;
}

static float softbox(float3 d, float3 c, float3 up, float2 half_, float2 soft) {
    float3 r = normalize(cross(up, c)), v = cross(c, r);
    float z = dot(d, c);
    if (z <= 0.02) return 0;
    float2 q = abs(float2(dot(d, r), dot(d, v)) / z) - half_;
    return smoothstep(soft.x, -soft.x, q.x) * smoothstep(soft.y, -soft.y, q.y);
}

// The studio: what a ray sees once it leaves the glass and misses the wall. World directions.
static float3 studio(float3 d, bool isDark) {
    float3 key = normalize(LAMP);
    float strip = softbox(d, key, float3(0.75, 0.62, 0.0), float2(0.10, 0.95), float2(0.05, 0.45));
    float fill = softbox(d, normalize(float3(0.9, 0.25, 0.25)), float3(0,1,0), float2(0.35, 0.8), 0.35);
    float low = softbox(d, normalize(float3(-0.3, -0.95, 0.2)), float3(0,0,1), float2(1.0, 0.5), 0.5);
    float back = softbox(d, normalize(float3(0.75, 0.55, -0.42)), float3(0,1,0), float2(0.28, 0.9), 0.3);
    float edge = softbox(d, normalize(float3(-0.85, -0.25, -0.10)), float3(0,1,0), float2(0.30, 1.3), 0.35);
    if (isDark) {
        return float3(0.008, 0.016, 0.020) + strip * float3(30, 34, 33) + fill * float3(0.04, 0.55, 0.55)
             + low * float3(0.10, 0.75, 0.66) + back * float3(1.4, 4.6, 4.0) + edge * float3(0.8, 3.0, 2.6);
    }
    float sky = smoothstep(-0.8, 0.8, d.y);
    float card = max(edge, softbox(d, normalize(float3(0.95, -0.30, 0.0)), float3(0,1,0), float2(0.35, 1.4), 0.3));
    return mix(float3(0.16, 0.34, 0.37), float3(0.98, 1.0, 1.02), sky) * (1 - 0.80 * card) + strip * 22.0;
}

static float3 ballColor(bool isDark) { return isDark ? float3(0.42, 1.0, 0.83) : float3(0.30, 0.94, 0.80); }

static float3 wall(float2 w, constant GlassUniforms &u, constant GlassFrame &f, texture2d<float> caustic, texture2d<float> shade) {
    constexpr sampler s(filter::linear, address::clamp_to_edge);
    float2 uv = w / (2 * CAUSTIC_REACH) + 0.5;
    float2 inside = smoothstep(0.0, 0.08, uv) * smoothstep(1.0, 0.92, uv);
    float4 c = mix(float4(0, 0, 0, 1), float4(caustic.sample(s, uv).rgb, shade.sample(s, uv).r), inside.x * inside.y);
    float3 bw = f.toWorld * float3(u.ball, 0);
    float dz = bw.z - WALL_Z;
    float2 off = w - bw.xy;
    float pool = u.light * dz * dz * dz / pow(dot(off, off) + dz * dz, 1.5);
    float key = 1 / (1 + 0.020 * dot(w - float2(-3, 3), w - float2(-3, 3)));
    if (u.isDark) {
        return f.wall * (0.55 + 0.75 * key * mix(0.35, 1.0, c.a)) + c.rgb * float3(0.10) * key
             + float3(0.06, 1.0, 0.76) * pool * 0.016;
    }
    return f.wall * (0.80 + 0.22 * key) * mix(float3(0.67, 0.775, 0.79), float3(1), c.a) * mix(float3(1), float3(0.66, 0.97, 0.93), 0.95 * pool) + c.rgb * 0.60 * key;
}

static float3 shadeBall(float3 n, float3 v, constant GlassUniforms &u, float3x3 toWorld) {
    float3 nw = toWorld * n, vw = toWorld * v;
    float mu = saturate(-dot(n, v));
    float key = saturate(dot(nw, normalize(LAMP)) * 0.5 + 0.5);
    float F = 0.04 + 0.96 * pow(1 - mu, 5.0);
    float3 spec = studio(reflect(vw, nw), u.isDark) * F;
    if (u.isDark) {
        float3 glow = mix(float3(0.05, 0.56, 0.44), float3(0.86, 1.30, 1.16), smoothstep(-0.05, 1.12, mix(mu, key, 0.68)));
        float3 off = float3(0.10, 0.145, 0.15) * (0.12 + 0.9 * key * key);
        return mix(off, glow, u.light) + spec * 0.6;
    }
    float3 glow = mix(float3(0.0, 0.50, 0.46), float3(0.96, 1.05, 1.02), smoothstep(0.05, 0.98, mix(mu, key, 0.72)));
    float3 off = float3(0.86, 0.90, 0.91) * (0.35 + 0.65 * key);
    return mix(off, glow, u.light) + spec * 0.5;
}

static float hitBall(float3 o, float3 d, constant GlassUniforms &u, constant GlassFrame &f, thread float3 &n) {
    float3 q = o - float3(u.ball, 0);
    // A stretched ball while it moves fast, along its velocity.
    float sl = length(u.stretch);
    float3 ax = sl > 1e-4 ? float3(u.stretch / sl, 0) : float3(1, 0, 0);
    float k = 1 / (1 + sl) - 1;
    float3 qs = q + ax * dot(q, ax) * k, ds = d + ax * dot(d, ax) * k;
    float a = dot(ds, ds), b = dot(qs, ds), c = dot(qs, qs) - BALL_RADIUS * BALL_RADIUS, h = b * b - a * c;
    if (h < 0 || u.ballOn < 0.01) return -1;
    float t = (-b - sqrt(h)) / a;
    if (t < 1e-3) return -1;
    float3 ns = (qs + ds * t) / BALL_RADIUS;
    n = normalize(ns + ax * dot(ns, ax) * k);
    return t;
}

// Everything outside the glass, for a ray in object space.
static float3 outside(float3 o, float3 d, constant GlassUniforms &u, constant GlassFrame &f, texture2d<float> caustic, texture2d<float> shade, float lamp) {
    float3 n, dw = f.toWorld * d, col;
    float tb = hitBall(o, d, u, f, n);
    float3 room = studio(dw, u.isDark);
    if (dw.z < -0.02) {
        float3 ow = f.toWorld * o;
        float2 w = ow.xy + dw.xy * ((WALL_Z - ow.z) / dw.z);
        col = mix(room, wall(w, u, f, caustic, shade), smoothstep(0.15, 0.55, -dw.z));
    } else col = room;
    if (tb > 0) col = mix(col, shadeBall(n, d, u, f.toWorld) * mix(1.0, lamp, u.light), u.ballOn);
    return col;
}

static float fresnel(float c, float eta) {
    float s2 = eta * eta * (1 - c * c);
    if (s2 >= 1) return 1;
    float ct = sqrt(1 - s2), a = (eta * c - ct) / (eta * c + ct), b = (c - eta * ct) / (c + eta * ct);
    return 0.5 * (a * a + b * b);
}

// Light from the ball scattered toward the eye along o + d·[0,l], in closed form.
static float scatter(float3 o, float3 d, float l, float3 c) {
    float3 q = o - c;
    float b = dot(q, d), h = sqrt(max(dot(q, q) - b * b, 0.02));
    return (atan((l + b) / h) - atan(b / h)) / h;
}

static float3 absorption(bool isDark) { return isDark ? float3(5.0, 0.52, 0.55) : float3(2.1, 0.40, 0.36); }

static bool enterGlass(thread float3 &o, float3 d, constant GlassUniforms &u, thread Surface &s) {
    float inv = 1 / d.z, ta = (0.48 - o.z) * inv, tb = (-0.48 - o.z) * inv;
    float t = max(min(ta, tb), 0.0), end = max(ta, tb);
    for (int i = 0; i < 90 && t < end; i++) {
        s = glassSurface(o + d * t, u);
        if (s.d < 0.0002) { o += d * t; return true; }
        t += s.d * 0.96;
    }
    return false;
}
static float crossGlass(float3 o, float3 d, constant GlassUniforms &u, thread Surface &s) {
    float t = 0.012;
    for (int i = 0; i < 40; i++) {
        s = glassSurface(o + d * t, u);
        if (s.d > -0.0002) break;
        t += -s.d + 0.0001;
    }
    // Land on the surface itself: a step along the ray, by how squarely it meets it.
    t -= s.d / max(dot(s.n, d), 0.15);
    s = glassSurface(o + d * t, u);
    return t;
}

struct Varying { float4 pos [[position]]; };
vertex Varying glassFull(uint i [[vertex_id]]) {
    return { float4(i == 1 ? 3.0 : -1.0, i == 2 ? 3.0 : -1.0, 0, 1) };
}

fragment float4 glassTrace(Varying in [[stage_in]], constant GlassUniforms &u [[buffer(0)]], constant GlassFrame &f [[buffer(1)]],
                       texture2d<float> caustic [[texture(0)]], texture2d<float> shade [[texture(1)]]) {
    float2 px = (in.pos.xy + u.jitter - u.focus) / u.scale;
    const float cam = 13;
    float3 rw = normalize(float3(px.x, -px.y, -cam)), ow = float3(0, 0, cam);
    float3 o = f.toObj * ow, d = f.toObj * rw;

    float3 nb; float tb = hitBall(o, d, u, f, nb);
    float3 hit = o; Surface s;
    bool glass = enterGlass(hit, d, u, s);
    float tg = glass ? distance(hit, o) : 1e9;
    float3 col;
    if (!glass || (tb > 0 && tb < tg)) {
        col = outside(o, d, u, f, caustic, shade, 1);
    } else {
        float3 sig = absorption(u.isDark), thr = 1;
        float F = fresnel(saturate(-dot(d, s.n)), 1 / IOR);
        col = F * outside(hit + s.n * 0.004, reflect(d, s.n), u, f, caustic, shade, u.isDark ? 5 : 2);
        // Dark-field rim: a light behind the wall's edge, seen only where the glass turns away.
        if (u.isDark) {
            float g = 1 - saturate(-dot(d, s.n));
            col += float3(0.10, 0.95, 0.80) * (0.55 * pow(g, 5.0) + 0.10 * pow(g, 2.0)) * (0.55 + 0.75 * u.light);
        }
        thr *= 1 - F;
        float3 r = refract(d, s.n, 1 / IOR), p = hit;
        for (int b = 0; b < 6; b++) {
            float l = crossGlass(p, r, u, s);
            float glow = scatter(p, r, l, float3(u.ball, 0)) * u.light;
            float3 ab = exp(-sig * l);
            col += thr * sqrt(ab) * ballColor(u.isDark) * glow * (u.isDark ? 0.16 : 0.05);
            thr *= ab;
            p += r * l;
            float c = saturate(dot(r, s.n)), Fo = fresnel(c, IOR);
            if (Fo < 1) {
                // One path inside, split into colors as it leaves.
                float3 e = refract(r, -s.n, IOR);
                float3 out = outside(p + s.n * 0.004, normalize(e), u, f, caustic, shade, 2);
                col += thr * (1 - Fo) * out;
            }
            thr *= Fo;
            if (max(thr.g, thr.b) < 0.015) break;
            r = reflect(r, -s.n);
            p -= s.n * 0.002;
        }
        col += thr * (u.isDark ? float3(0.02, 0.24, 0.21) : float3(0.55, 0.75, 0.76));
    }
    if (u.isDark) {
        float reach = (tb > 0 || glass) ? min(tb > 0 ? tb : 1e9, tg) : 30;
        float c = length(cross(d, float3(u.ball, 0) - o));
        col += ballColor(1) * u.light * u.ballOn * 0.030 * exp(-c * 1.9) / (0.06 + c * c) * (reach > 20 ? 1.0 : 0.35);
    }
    // The code passes read alpha as how much of the sample hit the glass or ball.
    return float4(max(col, 0.0), glass || tb > 0 ? 1 : 0);
}

// Shadow of the glass and ball on the wall, then photons through the glass added over it.
fragment float4 glassShadow(Varying in [[stage_in]], constant GlassUniforms &u [[buffer(0)]], constant GlassFrame &f [[buffer(1)]],
                        constant float &res [[buffer(2)]]) {
    float2 w = (in.pos.xy / res - 0.5) * 2 * CAUSTIC_REACH;
    float3 L = normalize(LAMP), o = float3(w, WALL_Z), od = f.toObj * L;
    float3 oo = f.toObj * o;
    float t = max((-0.48 - oo.z) / od.z, 0.0), end = (0.48 - oo.z) / od.z, vis = 1;
    for (int i = 0; i < 24 && t < end; i++) {
        float d = glassSurface(oo + od * t, u).d;
        vis = min(vis, 0.5 + 0.5 * d / (0.05 * t + 0.02));
        if (vis < 0) break;
        t += max(abs(d) * 0.9, 0.03);
    }
    float3 q = float3(u.ball, 0) - oo;
    float along = dot(q, od), dist = length(q - od * along) - BALL_RADIUS;
    float vb = mix(1.0, smoothstep(-1.0, 1.0, dist / (0.07 * max(along, 0.1))), u.ballOn * (1 - 0.35 * u.light));
    vis = smoothstep(0.0, 1.0, saturate(vis));
    return float4(vis * vb);
}

struct Photon { float4 pos [[position]]; float size [[point_size]]; float3 power; };
vertex Photon glassPhoton(uint i [[vertex_id]], constant GlassUniforms &u [[buffer(0)]], constant GlassFrame &f [[buffer(1)]],
                       constant float &res [[buffer(2)]], constant float4 &grid [[buffer(3)]]) {
    Photon v; v.pos = float4(2, 2, 0, 1); v.size = grid.z; v.power = 0;
    uint n = uint(grid.x);
    float2 c = (float2(i % n, i / n) + fract(grid.w * float2(0.7549, 0.5698) + 0.5)) / float(n) * 2 - 1;
    float3 L = normalize(LAMP), r = normalize(cross(float3(0,1,0), L)), up = cross(L, r);
    float3 ow = L * 8 + (r * c.x + up * c.y) * grid.y;
    float3 o = f.toObj * ow, d = f.toObj * -L;
    Surface s;
    if (!enterGlass(o, d, u, s)) return v;
    float3 thr = 1 - fresnel(saturate(-dot(d, s.n)), 1 / IOR), sig = absorption(u.isDark);
    float3 dir = refract(d, s.n, 1 / IOR);
    for (int b = 0; b < 3; b++) {
        float l = crossGlass(o, dir, u, s);
        thr *= exp(-sig * l * 0.8);
        o += dir * l;
        float Fo = fresnel(saturate(dot(dir, s.n)), IOR);
        if (Fo < 0.9) {
            float3 e = f.toWorld * refract(dir, -s.n, IOR), w = f.toWorld * o;
            if (e.z > -0.05) return v;
            float2 q = w.xy + e.xy * ((WALL_Z - w.z) / e.z);
            v.pos = float4(q.x / CAUSTIC_REACH, -q.y / CAUSTIC_REACH, 0, 1);
            v.power = thr * (1 - Fo);
            return v;
        }
        dir = reflect(dir, -s.n); o -= s.n * 0.002;
    }
    return v;
}
fragment float4 glassPhotonFrag(Photon in [[stage_in]], float2 c [[point_coord]], constant float &gain [[buffer(0)]]) {
    float r = length(c - 0.5) * 2;
    return float4(in.power * gain * pow(saturate(1 - r * r), 2.0), 0);
}

static float hash(float2 p) { float3 q = fract(float3(p.xyx) * 0.1031); q += dot(q, q.yzx + 33.33); return fract((q.x + q.y) * q.z); }

// Linear light to the colors on screen.
static float3 developed(float3 c, constant GlassUniforms &u, constant GlassFrame &f) {
    c = max(f.turn * c, 0.0);
    if (u.isDark) { c = c * (1 + c / 5.0) / (1 + c * 0.42); }
    else { float3 k = max(c - 0.80, 0.0); c = min(c, 0.80) + 0.2 * (1 - exp(-k * 5.0)); }
    float lum = dot(c, float3(0.23, 0.69, 0.08));
    c = saturate(mix(c, float3(lum), (u.isDark ? 0.02 : 0.05) + 0.25 * smoothstep(0.5, 0.95, lum)));
    return select(1.055 * pow(c, 1 / 2.4) - 0.055, c * 12.92, c < 0.0031308);
}

fragment float4 glassResolve(Varying in [[stage_in]], constant GlassUniforms &u [[buffer(0)]], constant GlassFrame &f [[buffer(1)]],
                         texture2d<float> acc [[texture(0)]]) {
    float3 c = developed(acc.read(uint2(in.pos.xy)).rgb, u, f);
    // Dithered, or the wall's slow falloff would band.
    c += (hash(in.pos.xy) - 0.5) / 400.0;
    return float4(c, 1);
}

// The same scene typed out in ASCII, for the Matrix theme. The scene is traced into a few texels per
// character, `glassPick` chooses each cell's character and color, and `glassPrint` types them.

// Matches CodeUniforms in GlassRenderer.swift.
struct CodeUniforms { float2 cell, grid; float entrance; };
// These match CodeSheet.swift. Characters are printable ASCII from the space up.
constant int CHARACTERS = 95;
constant int TEXELS_X = 4, TEXELS_Y = 8, TEXELS = TEXELS_X * TEXELS_Y;

// A digit or capital, as an index from the space.
static uint codeLetter(float r) { uint n = min(uint(r * 36), 35u); return n < 10 ? 16 + n : 23 + n; }

// One texel per cell: its color, and in alpha the index of its character.
fragment float4 glassPick(Varying in [[stage_in]], constant GlassUniforms &u [[buffer(0)]], constant GlassFrame &f [[buffer(1)]],
                      constant CodeUniforms &k [[buffer(2)]], constant float *shapes [[buffer(3)]], texture2d<float> acc [[texture(0)]]) {
    uint2 cell = uint2(in.pos.xy);
    float s[TEXELS]; float3 sum = 0; float top = 0, low = 1e9, solid = 0;
    for (int y = 0; y < TEXELS_Y; y++) for (int x = 0; x < TEXELS_X; x++) {
        float4 t = acc.read(cell * uint2(TEXELS_X, TEXELS_Y) + uint2(x, y));
        float3 c = developed(t.rgb, u, f);
        // On a cell the outline crosses, only what is inside counts.
        float l = max(c.g, max(c.r, c.b));
        s[y * TEXELS_X + x] = l * mix(0.25, 1.0, t.a); sum += c * (0.02 + t.a); solid += t.a;
        top = max(top, s[y * TEXELS_X + x]); low = min(low, s[y * TEXELS_X + x]);
    }
    float3 mean = sum / (0.02 * TEXELS + solid); solid /= TEXELS;
    float level = max(mean.g, max(mean.r, mean.b)), m = max(level, 1e-3);
    float2 at = float2(cell);
    float r = hash(at + 0.37), r2 = hash(at + 91.7);
    // Toward the theme's own green, which the film curve pales.
    float grey = dot(mean, float3(1.0 / 3));
    float3 hue = max(grey + (mean - grey) * mix(1.75, 1.0, smoothstep(0.70, 0.98, level)), 0.0);
    hue /= max(max(hue.g, max(hue.r, hue.b)), 1e-3);

    // Each column's drop: a bright head that leaves the picture settling behind it.
    float start = 0.38 * hash(float2(at.x, 3.1)), travel = 0.62 - 0.17 * hash(float2(at.x, 8.7)), trail = 16;
    float behind = (k.entrance - start) / travel * (k.grid.y + trail) - at.y;
    if (behind < 0) return float4(0);
    float wet = saturate(1 - behind / trail);
    uint loose = codeLetter(hash(at + floor(k.entrance * 34) * 1.93));
    float3 dye = max(f.turn * float3(0.02, 1.0, 0.76), 0.0); dye /= max(dye.g, max(dye.r, dye.b));
    float3 drop = behind < 1 && wet > 0 ? mix(dye, float3(1), 0.75) : dye * wet * wet;
    // Light on the wall stops short of the project names.
    float reach = smoothstep(2.4, 1.1, length((at * float2(TEXELS_X, TEXELS_Y) + float2(TEXELS_X, TEXELS_Y) / 2 - u.focus) / u.scale));

    if (solid < 0.04) {
        // The wall: code that only shows where light falls on it.
        bool lit = solid == 0 && r2 < 0.62 * smoothstep(0.03, 0.22, level) + 0.05;
        float3 c = max(lit ? hue * saturate(level - 0.02) * 1.15 : 0, drop * 0.55) * reach;
        return float4(c, max(c.g, max(c.r, c.b)) < 0.01 ? 0.0 : float(wet > 0 ? loose : codeLetter(r)));
    }
    float edge = saturate((top - low) / max(top, 0.05));
    float shaped = max(smoothstep(0.45, 0.70, edge), step(solid, 0.97));
    float best = 1e9; uint pick = 0;
    for (int g = 1; g < CHARACTERS; g++) {
        bool letter = (g >= 16 && g < 26) || (g >= 33 && g < 59);
        float e = 0;
        for (int i = 0; i < TEXELS; i++) {
            float want = pow(s[i] / max(top, 1e-3), 1 + 3 * edge) * mix(0.25, 1.0, top);
            float d = want - shapes[g * TEXELS + i]; e += d * d;
        }
        e += (1 - shaped) * (letter ? 5.5 * hash(at + float2(g * 7.3, g * 1.7)) : 40);
        if (e < best) { best = e; pick = g; }
    }
    float bright = saturate(pow(max(m, top * 0.8 * shaped), 0.72) * 1.12);
    if (wet > 0.35) pick = loose;
    return float4(max(hue * bright, drop), float(pick));
}

fragment float4 glassPrint(Varying in [[stage_in]], constant GlassUniforms &u [[buffer(0)]], constant GlassFrame &f [[buffer(1)]],
                       constant CodeUniforms &k [[buffer(2)]], texture2d<float> cells [[texture(0)]], texture2d<float> atlas [[texture(1)]]) {
    constexpr sampler blend(filter::linear, address::clamp_to_edge);
    uint2 p = uint2(in.pos.xy), size = uint2(k.cell), cell = p / size, at = p % size;
    // The surface's own color: no lamp lights this wall, which GlassTint darkens to allow for one.
    float3 back = developed(f.wall / 0.83, u, f);
    // Phosphor: each lit cell bleeds a little into the ones around it.
    float2 uv = in.pos.xy / (k.cell * k.grid); float3 halo = 0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) halo += cells.sample(blend, uv + float2(x, y) * float2(1.0, 0.5) / k.grid).rgb;
    back += halo / 9 * 0.13;
    float4 c = cells.read(cell);
    float cover = c.a < 0.5 ? 0 : atlas.read(uint2(uint(c.a) * size.x + at.x, at.y)).r;
    // Never darker than the page, or faint characters would show as holes in a surface that isn't black.
    return float4(mix(back, max(back, c.rgb), cover), 1);
}

fragment float4 glassFade(Varying in [[stage_in]]) { return 0; }
