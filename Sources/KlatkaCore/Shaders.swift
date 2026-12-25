enum Shaders {
    static let source = #"""
#include <metal_stdlib>
using namespace metal;

struct V { float4 pos [[position]]; float2 uv; };
vertex V vs(uint i [[vertex_id]]) {
    float2 p = float2((i << 1) & 2, i & 2);
    V o; o.pos = float4(p * float2(2, -2) + float2(-1, 1), 0, 1); o.uv = p; return o;
}

constexpr sampler smp(filter::linear, mip_filter::linear, address::mirrored_repeat, max_anisotropy(8));
constexpr sampler smc(filter::linear, address::clamp_to_edge);

static float3 toLinear(float3 c) { c = max(c, 0); return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
static float3 toDisplay(float3 c) { c = max(c, 0); return select(1.055 * pow(c, 1 / 2.4) - 0.055, c * 12.92, c <= 0.0031308); }
static float luma(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }

// Stirs the bits of a number until nothing of its order is left. High bits have to come down first: small whole numbers have nothing below.
static uint stir(uint h) { h ^= h >> 15; h *= 0x6C62B6A5u; h ^= h >> 13; h *= 0x9A3F41D3u; return h ^ (h >> 16); }
static float hash(float2 p) { uint2 b = as_type<uint2>(p); return float(stir(stir(b.x + 0x51F2E8C7u) ^ b.y) >> 8) / 16777216.0; }
static float vnoise(float2 p) {
    float2 i = floor(p), f = fract(p); f = f * f * (3 - 2 * f);
    return mix(mix(hash(i), hash(i + float2(1, 0)), f.x), mix(hash(i + float2(0, 1)), hash(i + float2(1, 1)), f.x), f.y);
}

struct CellU {
    float4 crop;   // centre x,y  size w,h in source uv
    float4 warp;   // parallax shift x,y  radial amount  focus plane
    float4 gain;   // linear rgb gain, brightness of the background behind people
    float4 misc;   // roll, cell aspect, use depth, -
    float4 video;  // quarter turns, hdr, frames to average, width / height as stored
    float4 still;  // against hand shake: shift x,y  scale  rotation
};

static float2 toSource(float2 uv, constant CellU &u) {
    float2 q = uv - 0.5;
    if (u.misc.x != 0) {
        q.x *= u.misc.y;
        float s = sin(u.misc.x), c = cos(u.misc.x);
        q = float2(c * q.x - s * q.y, s * q.x + c * q.y);
        q.x /= u.misc.y;
    }
    return u.crop.xy + q * u.crop.zw;
}

// Looks along a smooth depth field from a slightly different place: x for people, y for the background.
static float2 along(float2 p, float2 uv, constant CellU &u, texture2d<float> field, bool front) {
    float2 s = (u.warp.xy + (uv - 0.5) * u.warp.z) * u.crop.zw, q = p;
    for (int i = 0; i < 5; i++) { float2 d = field.sample(smc, q).rg; q = p - s * ((front ? d.x : d.y) - u.warp.w); }
    return q;
}

fragment float4 photo(V in [[stage_in]], constant CellU &u [[buffer(0)]], texture2d<float> img [[texture(0)]], texture2d<float> field [[texture(1)]]) {
    float2 p = toSource(in.uv, u);
    if (u.misc.z > 0) p = along(p, in.uv, u, field, false);
    return float4(img.sample(smp, p).rgb * u.gain.rgb, 0.5);
}

// People over the completed background, each moving on its own.
fragment float4 layered(V in [[stage_in]], constant CellU &u [[buffer(0)]], texture2d<float> plate [[texture(0)]], texture2d<float> field [[texture(1)]], texture2d<float> front [[texture(2)]]) {
    float2 p = toSource(in.uv, u);
    if (u.still.x > 0) {        // the person steps out of the photograph, like a figure cut from paper
        float k = u.still.x, asp = u.misc.y, up = saturate(k); float2 c = u.still.zw;
        float2 to = toSource(c + (in.uv - c) / (1 + 0.075 * k), u);
        if (u.misc.z > 0) to = along(to, in.uv, u, field, true);
        float2 px = u.crop.zw * float2(1 / asp, 1);                       // one frame height, in the picture
        float4 f = front.sample(smp, to);
        float edge = 0, shade = 0, w = 0, r0 = u.still.y * (0.80 + 0.40 * vnoise(in.uv * float2(asp, 1) * 26));
        for (int i = 0; i < 24; i++) { float an = i * 0.2618; float2 o = float2(cos(an), sin(an)) * r0 * (i % 2 == 0 ? 1.0 : 0.55); edge = max(edge, front.sample(smp, to + o * px).a); }
        for (int i = 0; i < 28; i++) { float r = sqrt((i + 0.5) / 28.0), an = i * 2.39996, g = 1 - 0.7 * r; shade += front.sample(smp, to + (float2(cos(an), sin(an)) * r * 0.040 - float2(0.011, 0.020)) * px, level(3)).a * g; w += g; }
        float2 q = toSource(c + (in.uv - c) * (1 - 0.05 * k), u);
        float3 b = 0;
        for (int i = 0; i < 16; i++) { float an = i * 2.39996, r = sqrt((i + 0.5) / 16.0) * 0.016 * up; b += plate.sample(smp, q + float2(cos(an), sin(an)) * r * px, bias(1.6 * up)).rgb / 16; }
        float l = luma(b);
        b = mix(b, mix(float3(l), b, 0.18) * float3(1.04, 1.0, 0.95) * 0.52, up);
        b *= 1 - 0.62 * up * shade / w;
        float line = smoothstep(0.55, 0.80, edge) * saturate(up * 1.6);
        float3 paper = float3(0.92, 0.90, 0.86);
        b = mix(b, paper, line * (1 - f.a) );
        return float4((f.rgb + b * (1 - f.a)) * u.gain.rgb, 0.12 + 0.83 * max(f.a, line));
    }
    float4 f = front.sample(smp, u.misc.z > 0 ? along(p, in.uv, u, field, true) : p);
    float3 b = plate.sample(smp, u.misc.z > 0 ? along(p, in.uv, u, field, false) : p).rgb * u.gain.w;
    return float4((f.rgb + b * (1 - f.a)) * u.gain.rgb, 0.12 + 0.83 * f.a);
}
fragment float4 people(V in [[stage_in]], constant CellU &u [[buffer(0)]], texture2d<float> field [[texture(1)]], texture2d<float> front [[texture(2)]]) {
    float2 p = toSource(in.uv, u);
    float4 f = front.sample(smp, u.misc.z > 0 ? along(p, in.uv, u, field, true) : p);
    return float4(f.rgb * u.gain.rgb, f.a);
}

static float3 hlg(float3 e) {
    const float a = 0.17883277, b = 0.28466892, c = 0.55991073;
    float3 l = select((exp((e - c) / a) + b) / 12.0, e * e / 3.0, e <= 0.5);
    float y = dot(l, float3(0.2627, 0.6780, 0.0593));
    l *= pow(max(y, 1e-5), 0.2);              // system gamma for a 1000 nit reference
    l *= 1000.0 / 203.0;                      // diffuse white at 1
    const float3x3 m = float3x3(float3(1.6605, -0.1246, -0.0182), float3(-0.5876, 1.1329, -0.1006), float3(-0.0728, -0.0083, 1.1187));
    l = max(m * l, 0);
    // roll highlights off, keep midtones
    float p = max(l.r, max(l.g, l.b));
    float k = 0.72, t = p <= k ? p : k + (1 - k) * (1 - exp(-(p - k) / (1 - k)));
    return l * (t / max(p, 1e-5));
}

static float3 yuv(texture2d<float> Y, texture2d<float> C, float2 p, float hdr) {
    float y = Y.sample(smp, p).r; float2 c = C.sample(smp, p).rg - 0.5;
    // 10-bit video range stored in the top bits of 16
    y = (y * 65535.0 / 64.0 - 64.0) / 876.0;
    c = (c * 65535.0 / 64.0) / 896.0;
    if (hdr > 0) return hlg(saturate(float3(y + 1.4746 * c.y, y - 0.16455 * c.x - 0.57135 * c.y, y + 1.8814 * c.x)));
    return toLinear(float3(y + 1.5748 * c.y, y - 0.1873 * c.x - 0.4681 * c.y, y + 1.8556 * c.x));
}

fragment float4 video(V in [[stage_in]], constant CellU &u [[buffer(0)]], array<texture2d<float>, 4> Y [[texture(0)]], array<texture2d<float>, 4> C [[texture(4)]]) {
    float2 p = toSource(in.uv, u);
    int turns = int(u.video.x);
    if (turns == 1) p = float2(p.y, 1 - p.x);
    else if (turns == 2) p = 1 - p;
    else if (turns == 3) p = float2(1 - p.y, p.x);
    float2 c0 = p - 0.5; c0.x *= u.video.w;
    float2 c1 = c0 * (1 + u.still.z) + u.still.w * float2(-c0.y, c0.x);
    p = 0.5 + float2(c1.x / u.video.w, c1.y) + u.still.xy;
    int n = max(1, int(u.video.z));
    float3 c = 0;
    for (int i = 0; i < n; i++) c += yuv(Y[i], C[i], p, u.video.y);
    return float4(c / n * u.gain.rgb, 0.5);
}

fragment float4 solid(V in [[stage_in]], constant float4 &c [[buffer(0)]]) { return c; }
fragment float4 copy(V in [[stage_in]], texture2d<float> a [[texture(0)]]) { return a.sample(smc, in.uv); }

// ---------------------------------------------------------------- transitions

struct TransU { float4 a; /* kind, progress, dx, dy */ float4 b; /* aspect, seed, focus x, focus y */ };

fragment float4 transition(V in [[stage_in]], constant TransU &u [[buffer(0)]], texture2d<float> A [[texture(0)]], texture2d<float> B [[texture(1)]]) {
    int kind = int(u.a.x); float p = saturate(u.a.y); float2 dir = u.a.zw; float2 uv = in.uv;
    float asp = u.b.x;
    // spread evenly over neighbouring pixels, so the few samples of a blur don't show as lines
    float dither = fract(52.9829189 * fract(dot(floor(in.pos.xy) + u.b.y * 5.588, float2(0.06711056, 0.00583715)))) - 0.5;
    if (kind == 1) {            // dissolve: highlights of the incoming picture arrive first, like light through film
        float4 a = A.sample(smc, uv), b = B.sample(smc, uv);
        float lb = saturate(sqrt(luma(b.rgb))), la = saturate(sqrt(luma(a.rgb)));
        float w = smoothstep(0.0, 1.0, saturate(p * 1.5 - 0.5 * (1 - 0.5 * lb - 0.5 * (1 - la))));
        return mix(a, b, w);
    }
    if (kind == 2) {            // whip: one continuous pan from A to B, fastest on the beat
        float e = p < 0.5 ? 16 * pow(p, 5) : 1 - pow(-2 * p + 2, 5) / 2;
        float v = p < 0.5 ? 80 * pow(p, 4) : 5 * pow(-2 * p + 2, 4);
        float len = v * 0.055;
        float3 c = 0; const int N = 44;
        for (int i = 0; i < N; i++) {
            float o = e + ((i + 0.5 + dither) / N - 0.5) * len;
            float2 q = uv + dir * o;
            float k = dot(q - 0.5, dir) / max(1e-4, dot(dir, dir));   // along the pan, in screens
            c += k < 0.5 ? A.sample(smp, q).rgb : B.sample(smp, q - dir).rgb;
        }
        return float4(c / N, 0.5);
    }
    if (kind == 3) {            // push: fly through A into B
        float e = p < 0.5 ? 8 * p * p * p * p : 1 - pow(-2 * p + 2, 4) / 2;
        float v = p < 0.5 ? 32 * p * p * p : 4 * pow(-2 * p + 2, 3);
        float2 f = u.b.zw;
        float sa = exp(-e * 1.25), sb = exp((1 - e) * 1.25);
        float w = smoothstep(0.38, 0.62, e);
        float3 c = 0; const int N = 32;
        for (int i = 0; i < N; i++) {
            float k = 1 + ((i + 0.5 + dither) / N - 0.5) * v * 0.075;
            float3 a = A.sample(smp, f + (uv - f) * sa * k).rgb, b = B.sample(smp, 0.5 + (uv - 0.5) * sb * k).rgb;
            c += mix(a, b, w);
        }
        return float4(c / N, 0.5);
    }
    if (kind == 4) {            // depth: the background changes first, whoever is in front stays a moment longer
        float4 a = A.sample(smc, uv), b = B.sample(smc, uv);
        float soft = 0.42;
        float e = p * p * (3 - 2 * p);
        float w = smoothstep(0, 1, saturate((e * (1 + soft) - a.a) / soft));
        return mix(a, b, w);
    }
    if (kind == 5) {            // light leak
        float4 a = A.sample(smc, uv), b = B.sample(smc, uv);
        float4 m = mix(a, b, smoothstep(0.3, 0.7, p));
        float2 q = float2(uv.x * asp, uv.y);
        float s = u.b.y;
        float n = vnoise(q * 1.1 + float2(p * 2.4 + s, s * 1.7)) * 0.65 + vnoise(q * 2.3 - float2(p * 1.6, s)) * 0.35;
        float sweep = exp(-pow((uv.x + (n - 0.5) * 0.7 - mix(-0.45, 1.45, dir.x >= 0 ? p : 1 - p)) * 2.0, 2.0));
        float env = sin(p * M_PI_F);
        float g = sweep * env * 0.95 + pow(env, 5.0) * n * 0.42;
        float3 warm = mix(float3(1.0, 0.24, 0.05), float3(1.0, 0.74, 0.38), saturate(g));
        return float4(m.rgb * (1 + g * 0.35) + warm * g * 0.95, 0.5);
    }
    if (kind == 6) {            // dip
        float4 a = A.sample(smc, uv), b = B.sample(smc, uv);
        float x = p < 0.5 ? 1 - smoothstep(0.0, 0.46, p) : smoothstep(0.54, 1.0, p);
        // close the exposure instead of multiplying to grey
        float3 c = p < 0.5 ? a.rgb : b.rgb;
        return float4(c * pow(x, 2.0), 0.5);
    }
    if (kind == 7) {            // flash: only after the cut
        float4 b = p < 0.5 ? A.sample(smc, uv) : B.sample(smc, uv);
        float k = p < 0.5 ? 0 : exp(-(p - 0.5) * 9.0);
        return float4(b.rgb * (1 + 2.6 * k) + float3(1.0, 0.93, 0.82) * 0.5 * k, b.a);
    }
    if (kind == 8) {            // rack focus: lights open up into soft discs, then the next picture comes into focus
        float r = pow(sin(p * M_PI_F), 1.4) * 0.030, w = smoothstep(0.36, 0.64, p);
        float3 c = 0; float n = 0;
        for (int i = 0; i < 72; i++) {
            float q = sqrt((i + 0.5 + dither * 0.8) / 72.0), an = i * 2.39996;
            float2 o = float2(cos(an), sin(an) * asp) * q * r;
            float3 x = mix(A.sample(smp, uv + o).rgb, B.sample(smp, uv + o).rgb, w);
            float g = 1 + 5 * smoothstep(0.5, 1.4, luma(x));
            c += x * g; n += g;
        }
        return float4(c / n, 0.5);
    }
    if (kind == 10) {           // slide: the next picture pushes in over the last one, which gives way more slowly
        float3 c = 0; const int N = 32;
        for (int i = 0; i < N; i++) {
            float q = saturate(p + ((i + 0.5 + dither) / N - 0.5) * 0.045);
            float e = q < 0.5 ? 16 * pow(q, 5) : 1 - pow(-2 * q + 2, 5) / 2;
            float2 b = uv - dir * (1 - e);
            bool in_ = all(b >= 0) && all(b <= 1);
            float edge = dir.x != 0 ? (dir.x > 0 ? -b.x : b.x - 1) : (dir.y > 0 ? -b.y : b.y - 1);
            c += in_ ? B.sample(smc, b).rgb : A.sample(smp, uv + dir * 0.28 * e).rgb * (1 - 0.45 * e) * (1 - 0.35 * exp(-max(edge, 0.0) * 22) * (1 - e));
        }
        return float4(c / N, 0.5);
    }
    if (kind == 11) {           // tiles: the next picture is uncovered quarter by quarter, round the middle like a pinwheel
        float2 id = floor(uv * 2), f = fract(uv * 2);
        int q = int(id.x) + 2 * int(id.y), at[4] = { 0, 1, 3, 2 };
        int turn = int(u.b.y) % 4, n = (at[q] + turn) % 4;
        float2 way = q == 0 ? float2(1, 0) : q == 1 ? float2(0, 1) : q == 3 ? float2(-1, 0) : float2(0, -1);
        float x = saturate((p - n * 0.25) / 0.21), e = 1 - pow(1 - x, 4.0);
        float along = dot(f - 0.5, way) + 0.5;                             // 0 where it starts to open
        float aa = fwidth(along) + 1e-4;
        float3 a = A.sample(smc, uv).rgb, b = B.sample(smp, uv - way * (1 - e) * 0.055).rgb;
        a *= 1 - 0.55 * exp(-max(along - e, 0.0) * 14) * step(0.001, x);
        return float4(mix(a, b, x <= 0 ? 0 : saturate((e - along) / aa + 0.5)), 0.5);
    }
    if (kind == 12) {           // strips: run past each other, every other one the other way
        const int S = 6; bool tall = abs(dir.x) >= abs(dir.y); float m = tall ? uv.x : uv.y;
        int n = min(S - 1, int(m * S)); float s = n % 2 == 0 ? 1.0 : -1.0, late = abs(n - (S - 1) * 0.5) / (S * 0.5) * 0.26;
        float2 way = tall ? float2(0, s) : float2(s, 0);
        float3 c = 0; const int N = 22;
        for (int i = 0; i < N; i++) {
            float q = saturate((p + ((i + 0.5 + dither) / N - 0.5) * 0.05 - late) / 0.74);
            float e = q < 0.5 ? 16 * pow(q, 5) : 1 - pow(-2 * q + 2, 5) / 2;
            float2 b = uv - way * (1 - e);
            c += all(b >= 0) && all(b <= 1) ? B.sample(smc, b).rgb : A.sample(smc, uv + way * e).rgb;
        }
        float g = abs(fract(m * S + 0.5) - 0.5) / S * (tall ? asp : 1), busy = sin(p * M_PI_F);
        return float4(c / N * (1 - 0.5 * busy * exp(-g * 320)), 0.5);
    }
    if (kind == 13) {           // aperture: eight blades open onto the next picture
        float e = p < 0.5 ? 4 * p * p * p : 1 - pow(-2 * p + 2, 3) / 2;
        float2 q = (uv - u.b.zw) * float2(asp, 1); float turn = (1 - e) * 1.5, d = 0; int blade = 0;
        for (int i = 0; i < 8; i++) { float an = turn + i * 0.785398; float v = dot(q, float2(cos(an), sin(an))) + 0.05 * dot(q, float2(-sin(an), cos(an))); if (v > d) { d = v; blade = i; } }
        float R = e * (0.12 + 0.62 * asp), aa = fwidth(d) + 1e-4, open = saturate((R - d) / aa + 0.5);
        float3 b = B.sample(smp, 0.5 + (uv - 0.5) * (1 - 0.10 * (1 - e))).rgb;
        float an = turn + blade * 0.785398, sheen = 0.5 + 0.5 * dot(float2(cos(an), sin(an)), float2(-0.6, -0.8));
        float near = exp(-max(d - R, 0.0) * 3.2), shut = smoothstep(0.0, 0.10, p) * (1 - smoothstep(0.86, 1.0, p));
        float3 a = A.sample(smc, uv).rgb * (1 - 0.35 * smoothstep(0.0, 0.5, p));
        a = mix(a, float3(0.010) + sheen * sheen * 0.045, min(1.0, near * 1.6) * shut * 0.96);
        a += float3(1.0, 0.95, 0.88) * shut * 0.42 * smoothstep(3 * aa, 0.0, abs(d - R - 1.5 * aa)) * (0.3 + sheen);
        return float4(mix(a, b * (1 - 0.35 * shut * exp(-max(R - d, 0.0) * 14)), open), 0.5);
    }
    if (kind == 14) {           // spin: the camera turns out of one picture into the next
        float e = p < 0.5 ? 16 * pow(p, 5) : 1 - pow(-2 * p + 2, 5) / 2;
        float v = p < 0.5 ? 80 * pow(p, 4) : 5 * pow(-2 * p + 2, 4), s = dir.x >= 0 ? 1 : -1;
        const float total = 1.75; float3 c = 0; const int N = 48;
        float2 q = (uv - 0.5) * float2(asp, 1);
        for (int i = 0; i < N; i++) {
            float o = e + ((i + 0.5 + dither) / N - 0.5) * v * 0.062, an = (o < 0.5 ? o : o - 1) * total * s;
            float z = 1 - 0.24 * sin(saturate(o) * M_PI_F), cs = cos(an), sn = sin(an);
            float2 r = float2(cs * q.x - sn * q.y, sn * q.x + cs * q.y) * z / float2(asp, 1) + 0.5;
            c += o < 0.5 ? A.sample(smp, r).rgb : B.sample(smp, r).rgb;
        }
        return float4(c / N, 0.5);
    }
    if (kind == 15) {           // ribbed glass passes in front
        float e = p * p * (3 - 2 * p), at = mix(-0.55, 1.55, dir.x >= 0 ? e : 1 - e);
        const float ribs = 20 ; float r = uv.x * ribs, f = fract(r) - 0.5, id = floor(r);
        float far = ((id + 0.5) / ribs - at) * (dir.x >= 0 ? 1 : -1);        // > 0: the glass is not here yet
        float env = smoothstep(0.52, 0.10, abs(far));
        float bend = f * (0.25 + 3.4 * f * f) * env * 0.34;
        float2 q = uv + float2(bend, 0);
        float w = smoothstep(0.16, -0.16, far + f * 0.10);
        float3 a = 0, b = 0;
        for (int i = 0; i < 8; i++) { float2 o = float2(((i + 0.5 + dither) / 8 - 0.5) * 0.020 * env, 0); a += A.sample(smp, q + o).rgb; b += B.sample(smp, q + o).rgb; }
        float3 c = mix(a, b, w) / 8;
        c *= 1 - 0.38 * env * smoothstep(0.30, 0.5, abs(f));
        c += env * (0.055 * exp(-pow((f + 0.27) * 13, 2.0)) + 0.030 * exp(-pow((f - 0.33) * 20, 2.0)));
        return float4(c, 0.5);
    }
    if (kind == 16) {           // parting: the picture, with the letters on it, opens in the middle
        float q = saturate(p), e = q < 0.5 ? 8 * q * q * q * q : 1 - pow(-2 * q + 2, 4) / 2;
        bool up = abs(dir.y) > abs(dir.x); float m = up ? uv.y : uv.x, line = up ? u.b.w : 0.5, half_ = max(line, 1 - line) * e * 1.02;
        float side = m < line ? -1 : 1, gap = half_ - abs(m - line), aa = fwidth(m);
        float2 back = up ? float2(0, side * half_) : float2(side * half_, 0);
        float3 a = A.sample(smc, uv - back).rgb, b = B.sample(smp, 0.5 + (uv - 0.5) * (0.90 + 0.10 * e)).rgb;
        b *= mix(0.35, 1.0, e) * (1 - 0.5 * exp(-max(gap, 0.0) * 26) * (1 - e));
        return float4(mix(a, b, e <= 0 ? 0 : saturate(gap / aa + 0.5)), 0.5);
    }
    return p < 0.5 ? A.sample(smc, uv) : B.sample(smc, uv);
}

// ---------------------------------------------------------------- pictures in space

struct QuadU {
    float4 c;    // centre, opacity
    float4 x;    // half its width, as a direction; white border
    float4 y;    // half its height; softness of its shadow
    float4 tex;  // place in the atlas
    float4 p;    // shadow, brightness, extra blur, paper shade
    float4 v;    // movement while the shutter is open; also in full resolution?
};
struct SpaceU {
    float4 eye, eyeV, r, u, f, rV, uV, fV;
    float4 a;    // frame aspect, tan of half the field of view, pictures, samples
    float4 b;    // scene, floor height, brightness, seed
    float4 c;    // atlas width, frame width, frame height, time
};

static float3 seen(float3 c, float3 o, float3 d, float k, constant SpaceU &u, constant QuadU *Q, texture2d<float> atlas, texture2d<float> hero, float soft) {
    float len = length(d), pix = 2 * u.a.y / u.c.z;
    for (int i = 0; i < int(u.a.z); i++) {
        constant QuadU &q = Q[i];
        float3 P = q.c.xyz + q.v.xyz * k, N = normalize(cross(q.x.xyz, q.y.xyz)); float den = dot(d, N);
        if (abs(den) < 1e-5) continue;
        float t = dot(P - o, N) / den; if (t < 0.03) continue;
        float lx = length(q.x.xyz), ly = length(q.y.xyz); float3 h = o + d * t - P;
        float2 w = float2(dot(h, q.x.xyz) / lx, dot(h, q.y.xyz) / ly), half_ = float2(lx, ly), paper = half_ + q.x.w;
        float foot = t * pix / max(0.25, abs(den) / len) * (1 + soft * 3);
        if (q.p.x > 0) {
            float s = q.y.w; float2 e = abs(w - float2(0.35, -0.5) * s) - paper + s * 0.35; float sd = length(max(e, 0)) + min(max(e.x, e.y), 0.0);
            c *= 1 - q.p.x * (1 - smoothstep(-s, s, sd));
        }
        float2 in_ = paper - abs(w); float cover = saturate(in_.x / foot + 0.5) * saturate(in_.y / foot + 0.5) * q.c.w;
        if (cover <= 0) continue;
        float2 g = half_ - abs(w); float pic = q.x.w > 0 ? saturate(g.x / foot + 0.5) * saturate(g.y / foot + 0.5) : 1;
        float3 col = float3(0.80, 0.785, 0.755) * q.p.w * (1 - 0.10 * hash(floor(w * 260)));
        if (pic > 0) {
            float2 uv = float2(w.x / lx, -w.y / ly) * 0.5 + 0.5;
            float texels = foot / (2 * lx) * q.tex.z * u.c.x, lod = max(0.0, log2(max(texels, 1e-4))) + q.p.z + soft * 3.0;
            float2 m = 0.5 * exp2(lod) / (q.tex.zw * float2(u.c.x, atlas.get_height())); m = min(m, 0.2);
            float3 a = atlas.sample(smc, q.tex.xy + clamp(uv, m, 1 - m) * q.tex.zw, level(lod)).rgb;
            if (q.v.w > 0) { float s = foot / (2 * lx) * u.c.y; a = mix(hero.sample(smc, saturate(uv)).rgb, a, smoothstep(1.6, 3.2, s)); }
            col = mix(col, a, pic);
        }
        c = mix(c, col * q.p.y, cover);
    }
    return c;
}

fragment float4 space(V in [[stage_in]], constant SpaceU &u [[buffer(0)]], constant QuadU *Q [[buffer(1)]], texture2d<float> atlas [[texture(0)]], texture2d<float> hero [[texture(1)]]) {
    int S = int(u.a.w); float3 sum = 0; float r0 = hash(in.pos.xy + 0.37 * fract(u.c.w * 7.1)), r1 = hash(in.pos.yx * 1.3 + 9.1), r2 = hash(in.pos.xy * 0.7 + 3.3);
    float2 one = 1 / u.c.yz;
    for (int s = 0; s < S; s++) {
        float k = (s + r0) / S - 0.5;
        float2 uv = in.uv + (float2(fract(r1 + s * 0.7549), fract(r2 + s * 0.5698)) - 0.5) * one;
        float3 o = u.eye.xyz + u.eyeV.xyz * k, r = u.r.xyz + u.rV.xyz * k, up = u.u.xyz + u.uV.xyz * k, f = u.f.xyz + u.fV.xyz * k;
        float3 d = f + r * (2 * uv.x - 1) * u.a.y * u.a.x + up * (1 - 2 * uv.y) * u.a.y;
        float3 c;
        if (u.b.x < 0.5) {              // a dark room with a polished floor
            float sky = saturate(d.y / length(d) + 0.12);
            c = mix(float3(0.0105, 0.0100, 0.0115), float3(0.0030, 0.0030, 0.0036), smoothstep(0.0, 0.7, sky));
            if (d.y < -1e-4) {
                float t = (u.b.y - o.y) / d.y; float3 p = o + d * t; float away = length(p - o), gloss = 0.16 + 0.42 * pow(1 - saturate(-d.y / length(d)), 4.0);
                float3 m = seen(c * 0.7, p, float3(d.x, -d.y, d.z), k, u, Q, atlas, hero, 0.9);
                c = c * 0.55 + m * gloss * exp(-away * 0.045);
            }
        } else if (u.b.x < 1.5) {       // a table under one lamp
            float t = -o.z / min(d.z, -1e-3); float2 p = (o + d * t).xy;
            float wood = vnoise(float2(p.x * 1.3, p.y * 34)) * 0.5 + vnoise(float2(p.x * 4.1 + 7, p.y * 90)) * 0.3 + vnoise(p * float2(0.6, 7)) * 0.4;
            float pool = exp(-dot(p - float2(-0.4, 0.5), p - float2(-0.4, 0.5)) * 0.16);
            c = mix(float3(0.030, 0.021, 0.015), float3(0.085, 0.056, 0.037), wood) * (0.18 + 1.15 * pool);
        } else if (u.b.x < 2.5) c = float3(0.0045); 
        else c = float3(0.0040, 0.0052, 0.0064);
        sum += seen(c, o, d, k, u, Q, atlas, hero, 0);
    }
    return float4(sum / S * u.b.z, 0.5);
}

// ---------------------------------------------------------------- opening and ending

// Moments seen through the letters of the title, glowing a little into the dark around them.
fragment float4 window(V in [[stage_in]], texture2d<float> fill [[texture(0)]], texture2d<float> mask [[texture(1)]], constant float4 &u [[buffer(0)]]) {
    float m = mask.sample(smc, in.uv).a;
    float3 glow = 0; float n = 0;
    for (int i = 0; i < 40; i++) {
        float r = sqrt((i + 0.5) / 40.0), an = i * 2.39996 + hash(in.pos.xy) * 0.9;
        float2 q = in.uv + float2(cos(an), sin(an) * u.x) * r * 0.13; float g = 1 - r;
        glow += min(fill.sample(smc, q).rgb, 1.5) * mask.sample(smc, q).a * g; n += g;
    }
    float3 dark = float3(0.0065, 0.0060, 0.0060) + glow / n * 0.055;
    return float4(mix(dark, fill.sample(smc, in.uv).rgb, m), 0.5);
}

struct WallU { float4 a; /* tiles across the view, tiles across the wall, gutter, brightness */ float4 b; /* aspect, how much of the middle picture comes from the atlas, -, - */ };

// The camera pulls back from one picture until it is one of many.
fragment float4 wall(V in [[stage_in]], constant WallU &u [[buffer(0)]], texture2d<float> middle [[texture(0)]], texture2d<float> atlas [[texture(1)]]) {
    float z = u.a.x, g = u.a.y, asp = u.b.x;
    float2 pos = 0.5 + (in.uv - 0.5) * z / g, t = pos * g, id = floor(t), f = t - id;
    float2 dx = dfdx(pos), dy = dfdy(pos);
    if (any(pos < 0) || any(pos > 1)) return float4(0, 0, 0, 0.5);
    float2 gut = float2(u.a.z / asp, u.a.z);
    float2 d = min(f - gut, 1 - gut - f) * float2(asp, 1);
    float px = fwidth(t.y);
    float inside = saturate(min(d.x, d.y) / px + 0.5);
    float2 q = saturate((f - gut) / (1 - 2 * gut));
    float3 c;
    bool mid = all(id == (g - 1) / 2);
    float3 a = atlas.sample(smp, (id + clamp(q, 0.004, 0.996)) / g, gradient2d(dx, dy)).rgb;
    if (mid) {
        c = 0; float2 s = float2(dfdx(t.x), dfdy(t.y));
        for (int y = 0; y < 4; y++) for (int x = 0; x < 4; x++) c += middle.sample(smc, q + (float2(x, y) - 1.5) / 4 * s).rgb;
        c = mix(c / 16, a, u.b.y);
    } else c = a;
    float far = length((pos - 0.5) * float2(asp, 1));
    return float4(c * inside * u.a.w * (mid ? 1 : 1 - 0.25 * smoothstep(0.35, 1.0, far)), 0.5);
}

// ---------------------------------------------------------------- finishing

struct TitleU { float4 a; /* behind, shade, light from the scene, aspect */ };

fragment float4 titles(V in [[stage_in]], texture2d<float> bg [[texture(0)]], texture2d<float> txt [[texture(1)]], texture2d<float> front [[texture(2)]], constant TitleU &u [[buffer(0)]]) {
    float4 b = bg.sample(smc, in.uv), t = txt.sample(smc, in.uv);   // premultiplied, display-encoded
    float s = 1 - u.a.y * smoothstep(0.45, 1.0, in.uv.y) * (1 - smoothstep(0.35, 0.95, in.uv.x)) * 0.55;
    float3 under = b.rgb * s;
    if (t.a < 1e-4) return float4(under, b.a);
    float3 c = toLinear(t.rgb / t.a);
    if (u.a.x > 1.5) return float4(mix(b.rgb, c, t.a * smoothstep(0.2, 0.8, front.sample(smc, in.uv).a)), b.a);   // traced where people hide the letters
    if (u.a.x > 0) {
        // the letters stand in the room: people throw a faint, soft shadow on them ...
        float sh = 0, w = 0;
        for (int i = 0; i < 24; i++) {
            float r = sqrt((i + 0.5) / 24.0), an = i * 2.39996;
            float2 o = float2(cos(an), sin(an) * u.a.w) * r * 0.022;
            float g = 1 - 0.6 * r; sh += front.sample(smc, in.uv + o - float2(0.004, 0.006 * u.a.w), level(0)).a * g; w += g;
        }
        c *= 1 - 0.34 * sh / w;
        c *= mix(1.0, 0.75 + 0.5 * smoothstep(0.0, 0.6, luma(b.rgb)), u.a.z);
        // ... and every hair lies over them in its own colour
        float4 f = front.sample(smc, in.uv);
        c = f.rgb + (1 - f.a) * c;
    }
    return float4(mix(under, c, t.a), b.a);
}

fragment float4 bright(V in [[stage_in]], texture2d<float> a [[texture(0)]]) {
    float2 px = 1.0 / float2(a.get_width(), a.get_height());
    float3 c = 0;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) c += min(a.sample(smc, in.uv + float2(x, y) * px * 2.5).rgb, 4.0);
    c /= 9;
    float l = luma(c);
    return float4(c * smoothstep(0.55, 1.1, l), 1);
}

fragment float4 blur(V in [[stage_in]], texture2d<float> a [[texture(0)]], constant float4 &u [[buffer(0)]]) {
    float3 c = 0; float w = 0;
    for (int i = -10; i <= 10; i++) { float g = exp(-float(i * i) / 40.0); c += a.sample(smc, in.uv + u.xy * i).rgb * g; w += g; }
    return float4(c / w, 1);
}

struct AmbientU { float4 window; /* left, top, right, bottom */ float4 a; /* aspect, brightness */ };

// Around a picture that is shown whole: its own colours, darker towards the edges of the frame, with a soft shadow where the picture stands.
fragment float4 ambient(V in [[stage_in]], texture2d<float> img [[texture(0)]], constant AmbientU &u [[buffer(0)]]) {
    float3 c = img.sample(smc, in.uv).rgb;
    float l = luma(c); c = max(mix(float3(l), c, 1.25), 0.0);
    c *= u.a.y / (1 + 1.1 * l);
    float2 d = max(max(u.window.xy - in.uv, in.uv - u.window.zw), 0.0) * float2(u.a.x, 1);
    c *= 1 - 0.55 * exp(-length(d) * 16);
    float2 q = in.uv - 0.5; c *= 1 - 0.42 * smoothstep(0.25, 0.85, length(q));
    return float4(c, 0.5);
}

struct GradeU { float4 a; /* exposure, contrast, saturation, fade */ float4 sh; float4 hi; float4 fx; /* vignette, grain, halation, seed */ float4 size; /* w, h, fade-to-black, grain size */ };

fragment float4 finish(V in [[stage_in]], texture2d<float> img [[texture(0)]], texture2d<float> glow [[texture(1)]], constant GradeU &u [[buffer(0)]]) {
    float3 c = img.sample(smc, in.uv).rgb;
    float3 g = glow.sample(smc, in.uv).rgb;
    c += g * float3(1.0, 0.42, 0.22) * u.fx.z * 0.5;                // halation: light bouncing in the red layer
    c *= exp2(u.a.x);
    float2 q = in.uv - 0.5; q.x *= u.size.x / u.size.y * 0.75;
    c *= 1 - u.fx.x * smoothstep(0.25, 0.95, length(q) * 1.25);
    // shoulder instead of clipping
    float3 x = max(c, 0);
    c = select(0.8 + 0.2 * (1 - exp(-(x - 0.8) / 0.2 * 0.9)) , x, x < 0.8);
    float3 d = toDisplay(c);
    float l = luma(d);
    d = mix(float3(l), d, u.a.z);
    // contrast around middle grey, soft at both ends
    float3 s = d * d * (3 - 2 * d);
    d = mix(d, s, saturate((u.a.y - 1) * 2.2));
    l = luma(d);
    d += u.sh.rgb * (1 - smoothstep(0.0, 0.6, l));
    d *= mix(float3(1), u.hi.rgb, smoothstep(0.25, 1.0, l));
    d = u.a.w + d * (1 - u.a.w);
    // grain: strongest in the midtones, gone in pure black and white
    float2 cell = floor(in.pos.xy / u.size.w);
    float n = hash(cell + u.fx.w) + hash(cell * 1.7 + 31.7 + u.fx.w) + hash(cell.yx * 0.9 + 7.1 - u.fx.w) - 1.5;
    d += n * u.fx.y * 0.05 * (0.25 + 0.75 * saturate(4 * l * (1 - l)));
    d *= u.size.z;
    d += (hash(in.pos.xy + 0.5) - 0.5) / 1023.0;
    return float4(saturate(d), 1);
}
"""#
}
