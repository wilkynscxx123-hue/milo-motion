#include <CoreImage/CoreImage.h>
using namespace metal;

// The kernels behind MoreEffects.swift. Coordinates are pixels from the middle of the canvas, y up. Colors come as float4 and only rgb counts.
#define AT(q) s.sample(s.transform(q))

static float h1(float2 p) { p = fract(p * float2(123.34, 456.21)); p += dot(p, p + 45.32); return fract(p.x * p.y); }
static float2 h2(float2 p) { return float2(h1(p), h1(p + 17.17)); }
static float2 turned(float2 p, float a) { float c = cos(a), n = sin(a); return float2(c * p.x - n * p.y, n * p.x + c * p.y); }
static float soft(float2 p) {   // value noise, 0...1
    float2 i = floor(p), f = p - i, u = f * f * (3.0 - 2.0 * f);
    return mix(mix(h1(i), h1(i + float2(1, 0)), u.x), mix(h1(i + float2(0, 1)), h1(i + float2(1, 1)), u.x), u.y);
}
static float soft3(float3 p) {
    float z = floor(p.z), f = p.z - z;
    return mix(soft(p.xy + z * float2(37.0, 17.0)), soft(p.xy + (z + 1.0) * float2(37.0, 17.0)), f * f * (3.0 - 2.0 * f));
}
static float cloud(float3 p, int n) { float v = 0.0, a = 0.5, all = 0.0; for (int i = 0; i < n; i++) { v += a * soft3(p); all += a; p = float3(turned(p.xy, 0.6) * 2.03 + 11.3, p.z * 1.4 + 3.1); a *= 0.5; } return v / all; }
static float bright(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
static float3 toHSV(float3 c) {
    float4 p = mix(float4(c.bg, -1.0, 2.0 / 3.0), float4(c.gb, 0.0, -1.0 / 3.0), step(c.b, c.g));
    float4 q = mix(float4(p.xyw, c.r), float4(c.r, p.yzx), step(p.x, c.r));
    float d = q.x - min(q.w, q.y);
    return float3(abs(q.z + (q.w - q.y) / (6.0 * d + 1e-10)), d / (q.x + 1e-10), q.x);
}
static float3 fromHSV(float3 c) { float3 p = abs(fract(c.xxx + float3(1.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0); return c.z * mix(float3(1.0), saturate(p - 1.0), c.y); }

// MARK: Solids, as distances

static float sdBox(float3 p, float3 b) { float3 q = abs(p) - b; return length(max(q, 0.0)) + min(max(q.x, max(q.y, q.z)), 0.0); }
static float sdStar(float2 p, float r, float rf) {
    const float2 k1 = float2(0.809016994, -0.587785252), k2 = float2(-0.809016994, -0.587785252);
    p.x = abs(p.x); p -= 2.0 * max(dot(k1, p), 0.0) * k1; p -= 2.0 * max(dot(k2, p), 0.0) * k2; p.x = abs(p.x); p.y -= r;
    float2 ba = rf * float2(-k1.y, k1.x) - float2(0, 1);
    float h = clamp(dot(p, ba) / dot(ba, ba), 0.0, r);
    return length(p - ba * h) * sign(p.y * ba.x - p.x * ba.y);
}
static float sdHeart(float2 p) {
    p.x = abs(p.x); p.y += 0.55;
    if (p.y + p.x > 1.0) return length(p - float2(0.25, 0.75)) - 0.35355;
    float2 a = p - float2(0.0, 1.0), b = p - 0.5 * max(p.x + p.y, 0.0);
    return sqrt(min(dot(a, a), dot(b, b))) * sign(p.x - p.y);
}
static float carved(float flat, float z, float h) { float2 w = float2(flat, abs(z) - h); return min(max(w.x, w.y), 0.0) + length(max(w, 0.0)); }
static float solid(float3 p, int k, float aspect, float depth) {
    if (k == 0) return sdBox(p, float3(0.8));
    if (k == 1) return sdBox(p, float3(min(aspect, 1.6), min(1.0, 1.6 / aspect), depth) * 0.85);
    if (k == 2) { float2 d = abs(float2(length(p.xz), p.y)) - float2(0.75, 0.95); return min(max(d.x, d.y), 0.0) + length(max(d, 0.0)); }
    if (k == 3) { float3 r = float3(1.05, 1.05 * (0.4 + depth), 1.05); float a = length(p / r), b = length(p / (r * r)); return a * (a - 1.0) / max(b, 1e-4); }
    if (k == 4) return length(float2(length(p.xy) - 0.75, p.z)) - 0.1 - 0.3 * depth;
    if (k == 5) return carved(abs(length(p.xy) - 0.9) - 0.12, p.z, 0.05 + 0.4 * depth);
    if (k == 6) { float y = p.y + 0.75, r = max(abs(p.x), abs(p.z)); return max((r - 0.9 * (1.0 - y / 1.5)) * 0.857, -y); }
    if (k == 7) return (abs(p.x) + abs(p.y) + abs(p.z) - 1.15) * 0.57735;
    if (k == 8) { float2 q = abs(p.xy); return carved(max(q.x * 0.866025 + q.y * 0.5, q.y) - 0.85, p.z, 0.1 + 0.9 * depth); }
    if (k == 9) return carved(sdStar(p.xy, 1.05, 0.45), p.z, 0.05 + 0.6 * depth);
    if (k == 10) {   // two tetrahedra through each other
        float a = max(max(-p.x - p.y - p.z, p.x + p.y - p.z), max(-p.x + p.y + p.z, p.x - p.y + p.z));
        float b = max(max(p.x + p.y + p.z, -p.x - p.y + p.z), max(p.x - p.y - p.z, -p.x + p.y - p.z));
        return (min(a, b) - 0.85) * 0.57735;
    }
    if (k == 11) return carved(sdHeart(p.xy * 0.62) / 0.62, p.z, 0.05 + 0.6 * depth);
    if (k == 12) return min(sdBox(p, float3(1.05, 0.3, 0.3)), min(sdBox(p, float3(0.3, 1.05, 0.3)), sdBox(p, float3(0.3, 0.3, 1.05))));
    if (k == 13) { float3 q = abs(p); float outer = sdBox(p, float3(0.85)), w = 0.85 - 0.08 - 0.5 * depth; return max(outer, -min(max(q.x, q.y) - w, min(max(q.y, q.z) - w, max(q.z, q.x) - w))); }
    if (k == 14) return sdBox(p, float3(aspect, 1.0, depth) - 0.05) - 0.05;   // a screen
    return sdBox(p, float3(aspect, 1.0, depth));                              // a book
}

static constant int glyphs[8] = { 4096, 65600, 332772, 15255086, 23385164, 15252014, 13199452, 11512810 };

extern "C" { namespace coreimage {

/// As the eye sees it: plain color, evenly spaced from dark to light.
static float3 see(float4 s) { return linear_to_srgb(clamp(s.a > 0.0 ? s.rgb / s.a : s.rgb, 0.0, 1.0)); }
static float4 back(float3 c, float a) { return float4(srgb_to_linear(clamp(c, 0.0, 1.0)) * a, a); }

// MARK: Color

float4 miloLevels(sample_t s, float black, float white, float gamma, float2 out) {
    float3 c = pow(clamp((see(s) - black) / max(white - black, 0.001), 0.0, 1.0), 1.0 / max(gamma, 0.01));
    return back(mix(float3(out.x), float3(out.y), c), s.a);
}
float4 miloBalance(sample_t s, float4 low, float4 mid, float4 high) {
    float3 c = see(s); float l = bright(c);
    float a = 1.0 - smoothstep(0.0, 0.5, l), b = smoothstep(0.5, 1.0, l);
    return back(c + low.rgb * a + mid.rgb * (1.0 - a) * (1.0 - b) + high.rgb * b, s.a);
}
float4 miloTune(sample_t s, float4 lift, float4 gamma, float4 gain) { return back(pow(clamp(see(s) * gain.rgb + lift.rgb, 0.0, 1.0), 1.0 / max(gamma.rgb, 0.05)), s.a); }
// Turns, strengthens and lightens the hues around one of them. A reach of half a circle means all.
float4 miloHues(sample_t s, float target, float reach, float turn, float strength, float light) {
    float3 c = see(s), h = toHSV(c);
    float far = abs(fract(h.x - target + 0.5) - 0.5), k = reach >= 0.5 ? 1.0 : (1.0 - smoothstep(reach * 0.6, reach, far)) * smoothstep(0.02, 0.15, h.y);
    float3 n = fromHSV(float3(h.x + turn, clamp(h.y * strength, 0.0, 1.0), h.z));
    n = light > 0.0 ? mix(n, float3(1.0), light) : n * (1.0 + light);
    return back(mix(c, n, k), s.a);
}
float4 miloColorize(sample_t s, float hue, float strength, float light) {
    float l = clamp(bright(see(s)) + light, 0.0, 1.0);
    float3 full = fromHSV(float3(hue, strength, 1.0));
    return back(l < 0.5 ? full * l * 2.0 : mix(full, float3(1.0), l * 2.0 - 1.0), s.a);
}
float4 miloRamp(sample_t s, float4 a, float4 b, float4 c, float4 d, float4 e, float turn) {
    float x = clamp(bright(see(s)), 0.0, 1.0);
    x = turn == 0.0 ? x : fract(x + turn);
    x *= 4.0;
    float3 o = mix(a.rgb, b.rgb, saturate(x));
    o = mix(o, c.rgb, saturate(x - 1.0)); o = mix(o, d.rgb, saturate(x - 2.0)); o = mix(o, e.rgb, saturate(x - 3.0));
    return back(o, s.a);
}
float4 miloMap(sample_t s, float4 a, float4 b, float4 c, float mid) {
    float x = bright(see(s)), m = clamp(mid, 0.01, 0.99);
    return back(x < m ? mix(a.rgb, b.rgb, x / m) : mix(b.rgb, c.rgb, (x - m) / (1.0 - m)), s.a);
}
float4 miloTones(sample_t s, float4 a, float4 b, float4 c, float low, float high, float blur) {
    float x = bright(see(s)), w = max(blur, 0.004);
    return back(mix(mix(a.rgb, b.rgb, smoothstep(low - w, low + w, x)), c.rgb, smoothstep(high - w, high + w, x)), s.a);
}
float4 miloSpectrum(sample_t s, float shift, float spread, float strength) { float3 c = see(s); return back(fromHSV(float3(bright(c) * spread + shift, strength, mix(0.35, 1.0, bright(c)))), s.a); }
float4 miloPalette(sample_t s, float4 a, float4 b, float4 c, float4 d, float4 e, float blur) {
    float3 x = see(s), all[5] = { a.rgb, b.rgb, c.rgb, d.rgb, e.rgb }, sum = float3(0.0), best = a.rgb;
    float near = 10.0, weight = 0.0;
    for (int i = 0; i < 5; i++) { float g = distance(x, all[i]), w = 1.0 / pow(g + 0.01, 4.0); sum += all[i] * w; weight += w; if (g < near) { near = g; best = all[i]; } }
    return back(mix(best, sum / weight, blur), s.a);
}
float4 miloThreshold(sample_t s, float level, float blur, float4 dark, float4 light) { float w = max(blur, 0.004); return back(mix(dark.rgb, light.rgb, smoothstep(level - w, level + w, bright(see(s)))), s.a); }
float4 miloSpot(sample_t s, float4 keep, float reach, float blur, float rest) {
    float3 c = see(s), h = toHSV(c), k = toHSV(keep.rgb);
    float far = abs(fract(h.x - k.x + 0.5) - 0.5) * 2.0 + max(0.25 - h.y, 0.0) * 2.0;
    return back(mix(c, mix(float3(bright(c)), c, rest), smoothstep(reach, reach + max(blur, 0.01), far)), s.a);
}
float4 miloReplace(sample_t s, float4 from, float4 to, float reach, float blur) {
    float3 c = see(s), h = toHSV(c), a = toHSV(from.rgb), b = toHSV(to.rgb);
    float far = abs(fract(h.x - a.x + 0.5) - 0.5) * 2.0 + abs(h.y - a.y) * 0.3, k = 1.0 - smoothstep(reach, reach + max(blur, 0.01), far);
    float3 n = fromHSV(float3(h.x + b.x - a.x, clamp(h.y * (b.y + 0.05) / (a.y + 0.05), 0.0, 1.0), clamp(h.z * (b.z + 0.1) / (a.z + 0.1), 0.0, 1.0)));
    return back(mix(c, n, k), s.a);
}
float4 miloRemap(sample_t s, float r, float g, float b, float hsv) {
    float3 c = see(s), v = hsv > 0.5 ? toHSV(c) : c;
    float from[7] = { v.x, v.y, v.z, bright(c), 1.0 - bright(c), 0.0, 1.0 };
    float3 o = float3(from[int(r + 0.5)], from[int(g + 0.5)], from[int(b + 0.5)]);
    return back(hsv > 0.5 ? fromHSV(o) : o, s.a);
}
float4 miloMixer(sample_t s, float4 r, float4 g, float4 b) { float3 c = see(s); return back(float3(dot(c, r.rgb), dot(c, g.rgb), dot(c, b.rgb)), s.a); }
float4 miloDither(sample_t s, float cell, float steps, float4 dark, float4 light, float color, destination dest) {
    int2 q = int2(floor(dest.coord() / cell)) & 3;
    const int table[16] = { 0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5 };
    float t = (float(table[q.y * 4 + q.x]) + 0.5) / 16.0, n = max(steps - 1.0, 1.0);
    float3 c = see(s);
    if (color > 0.5) return back(floor(c * n + t) / n, s.a);
    return back(mix(dark.rgb, light.rgb, clamp(floor(bright(c) * n + t) / n, 0.0, 1.0)), s.a);
}
float4 miloSpill(sample_t s, float blue, float k) {
    float3 c = s.rgb;
    if (blue > 0.5) c.b = mix(c.b, min(c.b, max(c.r, c.g)), k); else c.g = mix(c.g, min(c.g, max(c.r, c.b)), k);
    return float4(c, s.a);
}
float4 miloStamp(sample_t s, float level, float blur, float flip) { float x = bright(see(s)); return s * smoothstep(level, level + max(blur, 0.004), flip > 0.5 ? 1.0 - x : x); }
float4 miloFar(sample_t s, float4 plate, float reach, float blur) { return s * smoothstep(reach, reach + max(blur, 0.004), distance(see(s), plate.rgb)); }
float4 miloBits(sample_t s, float value, float kind, float k) {
    float3 c = see(s); int3 b = int3(c * 255.0); int v = int(value);
    b = kind < 0.5 ? b ^ v : kind < 1.5 ? b & v : kind < 2.5 ? b | v : ((b << 2) | (b >> 6)) & 255;
    return back(mix(c, float3(b) / 255.0, k), s.a);
}
float4 miloFilm(sample_t s, float scale, float phase, float strength, destination dest) {
    float3 c = see(s); float2 p = dest.coord() / scale;
    float x = bright(c) * 1.6 + 0.35 * sin(p.x * 0.7 + p.y * 0.4) + phase;
    float3 o = 0.5 + 0.5 * cos(6.28318 * (x + float3(0.0, 0.33, 0.67)));
    return back(mix(c, 1.0 - (1.0 - c * 0.7) * (1.0 - o * 0.65), strength), s.a);
}
float4 miloGrain(sample_t s, float cell, float k, float tick, float color, destination dest) {
    float2 q = floor(dest.coord() / cell) + tick * 7.31;
    float3 n = color > 0.5 ? float3(h1(q), h1(q + 3.1), h1(q + 6.7)) : float3(h1(q));
    float3 c = see(s);
    return back(c + (n - 0.5) * k * (1.0 - 0.5 * bright(c)), s.a);
}
float4 miloBand(sample_t s, float2 way, float at, float width, float k, float4 tint, float only, destination dest) {
    float d = abs(dot(dest.coord(), way) - at) / max(width, 1.0), g = exp(-d * d * 4.0);
    return only > 0.5 ? s * g : float4(s.rgb + tint.rgb * g * k * s.a, s.a);
}
float4 miloLamp(sample_t s, float2 c, float radius, float blur, float dark, float k, float4 tint, destination dest) {
    float g = 1.0 - smoothstep(radius * (1.0 - blur), radius, distance(dest.coord(), c));
    return float4(s.rgb * mix(float3(1.0 - dark), tint.rgb * k, g), s.a);
}
float4 miloScan(sample_t s, float gap, float k, float phase, destination dest) { float x = 0.5 + 0.5 * sin((dest.coord().y / gap + phase) * 6.28318); return float4(s.rgb * mix(1.0 - k, 1.0, x), s.a); }

// MARK: Mattes

float4 miloClock(sample_t s, float2 c, float from, float to, float blur, destination dest) {
    float2 d = dest.coord() - c; float a = fract(atan2(d.x, d.y) / 6.28318 + 1.0), w = max(blur, 0.0015);
    float k = smoothstep(from - w, from + w, a) * (1.0 - smoothstep(to - w, to + w, a));
    if (from <= 0.0) k = 1.0 - smoothstep(to - w, to + w, a);
    return s * (to >= 1.0 && from <= 0.0 ? 1.0 : k);
}
float4 miloGone(sample_t s, float cell, float k, float blur, float seed, float blocks, destination dest) {
    float2 p = dest.coord() / cell + seed * 3.7;
    float n = blocks > 0.5 ? h1(floor(p)) : clamp((cloud(float3(p, seed), 4) - 0.25) * 2.0, 0.0, 1.0), w = max(blur, 0.01);
    return s * smoothstep(k * (1.0 + 2.0 * w) - w, k * (1.0 + 2.0 * w), n + w * 0.5);
}
float4 miloBlinds(sample_t s, float2 way, float width, float k, destination dest) { return s * step(fract(dot(dest.coord(), way) / width), k); }
float4 miloVapour(sampler s, float cell, float k, float rise, float seed, destination dest) {
    float2 p = dest.coord(), q = p;
    float n = cloud(float3(p / cell / 6.0, seed), 3);
    float mine = saturate(k * 1.8 - n * 0.8);
    q -= mine * mine * rise * float2((soft(p / cell + seed) - 0.5) * 1.4, 0.6 + 0.8 * h1(floor(p / cell) + seed));
    float dust = h1(floor(q / cell * 2.0) + seed);
    return AT(q) * (1.0 - smoothstep(0.55, 1.0, mine)) * step(mine * 0.9, dust + 0.1);
}

// MARK: Bending the picture

float4 miloBulge(sampler s, float2 c, float radius, float k, destination dest) {
    float2 d = dest.coord() - c; float r = length(d) / radius;
    if (r >= 1.0 || r < 1e-4) return AT(dest.coord());
    float n = k > 0.0 ? pow(r, k) : mix(1.0, 1.0 / max(r, 0.15), -k * (1.0 - r) * (1.0 - r));
    return AT(c + d * mix(n, 1.0, smoothstep(0.8, 1.0, r)));
}
float4 miloRipple(sampler s, float2 c, float wave, float amp, float phase, float reach, destination dest) {
    float2 d = dest.coord() - c; float r = max(length(d), 0.001);
    return AT(dest.coord() + d / r * sin(r / wave * 6.28318 - phase) * amp * exp(-r / reach));
}
float4 miloShock(sampler s, float2 c, float radius, float width, float k, destination dest) {
    float2 d = dest.coord() - c; float r = max(length(d), 0.001), x = (r - radius) / max(width, 1.0);
    return AT(dest.coord() - d / r * k * x * exp(-x * x * 2.0) * 2.0);
}
float4 miloTurb(sampler s, float scale, float k, float t, float depth, float way, destination dest) {
    float2 p = dest.coord(), q = p / scale; int n = int(depth);
    float2 o = float2(cloud(float3(q, t), n), cloud(float3(q + 31.7, t + 9.2), n)) - 0.5;
    if (way > 1.5) o.x = 0.0; else if (way > 0.5) o.y = 0.0;
    return AT(p + o * 2.0 * k);
}
float4 miloFractal(sampler s, float scale, float k, float t, destination dest) {
    float2 p = dest.coord(), q = p / scale;
    for (int i = 0; i < 4; i++) q += 0.55 * float2(sin(q.y * 1.7 + t + float(i)), cos(q.x * 1.5 - t * 0.8 + float(i) * 1.3)) / float(i + 1);
    return AT(mix(p, q * scale, k));
}
float4 miloFlag(sampler s, float4 r, float amp, float wave, float phase, float shade, destination dest) {
    float2 p = dest.coord(); float x = saturate((p.x - r.x) / r.z), a = (p.x / wave) * 6.28318 - phase, k = smoothstep(0.0, 0.35, x);
    float4 c = AT(p + float2(0.0, sin(a) * amp * k));
    return float4(c.rgb * (1.0 + cos(a) * shade * k), c.a);
}
float4 miloPolar(sampler s, float4 r, float way, float k, destination dest) {
    float2 p = dest.coord(), m = r.xy + r.zw * 0.5, d = p - m, q; float big = min(r.z, r.w) * 0.5;
    if (way < 0.5) q = float2(r.x + fract(atan2(d.x, d.y) / 6.28318 + 0.5) * r.z, r.y + (1.0 - length(d) / big) * r.w);
    else { float a = ((p.x - r.x) / r.z - 0.5) * 6.28318, l = (1.0 - (p.y - r.y) / r.w) * big; q = m + float2(sin(a), cos(a)) * l; }
    return AT(mix(p, q, k));
}
// A picture that holds everything around the camera, seen through a lens or turned as a whole.
float4 miloAround(sampler s, float4 r, float3 turn, float lens, float whole, destination dest) {
    float2 p = (dest.coord() - r.xy) / r.zw - 0.5; float3 d;
    if (whole > 0.5) { float a = p.x * 6.28318, b = p.y * 3.14159; d = float3(sin(a) * cos(b), sin(b), cos(a) * cos(b)); }
    else d = normalize(float3(p.x * r.z / r.w * 2.0, p.y * 2.0, 1.0 / tan(lens * 0.5)));
    d.xy = turned(d.xy, turn.z); d.yz = turned(d.yz, turn.y); d.xz = turned(d.xz, turn.x);
    float2 u = float2(atan2(d.x, d.z) / 6.28318, asin(clamp(d.y, -1.0, 1.0)) / 3.14159) + 0.5;
    return AT(clamp(r.xy + u * r.zw, r.xy + 0.5, r.xy + r.zw - 0.5));
}
float4 miloBend(sampler s, float4 r, float angle, float axis, destination dest) {
    float2 m = r.xy + r.zw * 0.5, p = turned(dest.coord() - m, -axis); float w = abs(cos(axis)) * r.z + abs(sin(axis)) * r.w;
    if (abs(angle) < 0.001) return AT(dest.coord());
    float R = w / angle; float2 d = float2(p.x, p.y + R) * sign(R);
    float2 q = float2(atan2(d.x, d.y) * R, (length(d) - abs(R)) * sign(R));
    if (abs(q.x) > w * 0.5 + 1.0) return float4(0.0);
    return AT(turned(q, axis) + m);
}
float4 miloSqueeze(sampler s, float4 r, float k, float tall, destination dest) {
    float2 m = r.xy + r.zw * 0.5, p = dest.coord() - m, n = p / r.zw;
    if (tall > 0.5) p.y /= max(1.0 - k * cos(clamp(n.x, -0.5, 0.5) * 3.14159), 0.05); else p.x /= max(1.0 - k * cos(clamp(n.y, -0.5, 0.5) * 3.14159), 0.05);
    return AT(p + m);
}
float4 miloSegment(sampler s, float2 way, float from, float to, float extra, destination dest) {
    float2 p = dest.coord(); float x = dot(p, way) + extra * 0.5, q;
    q = x < from ? x : x < to + extra ? from + (x - from) * (to - from) / max(to - from + extra, 0.01) : x - extra;
    return AT(p + way * (q - dot(p, way)));
}
float4 miloGlass(sampler s, float cell, float k, float kind, float angle, destination dest) {
    float2 p = dest.coord(), q = turned(p, -angle) / cell, f = fract(q) - 0.5, o;
    if (kind < 0.5) o = float2(f.x * abs(f.x) * 2.0, 0.0);                    // ribs
    else if (kind < 1.5) o = f * dot(f, f) * 4.0;                             // blocks
    else if (kind < 2.5) { float2 c = float2(0.0); float near = 9.0; for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { float2 g = floor(q) + float2(x, y), at = g + h2(g); float d = distance(q, at); if (d < near) { near = d; c = at; } } o = (q - c) * near * 1.5; }   // drops
    else o = (h2(floor(p / max(cell * 0.05, 1.0))) - 0.5);                    // frost
    return AT(p + turned(o, angle) * k);
}
float4 miloLiquid(sampler s, float2 c, float2 size, float corner, float edge, float k, float shine, float4 tint, destination dest) {
    float2 p = dest.coord() - c, a = abs(p) - size + corner; float d = length(max(a, 0.0)) + min(max(a.x, a.y), 0.0) - corner;
    if (d > 0.0) return AT(dest.coord());
    float2 n = normalize(float2(a.x > a.y || a.x > 0.0 ? sign(p.x) * max(a.x, 0.02 * size.x) : p.x / size.x * 0.2, a.y > a.x || a.y > 0.0 ? sign(p.y) * max(a.y, 0.02 * size.y) : p.y / size.y * 0.2) + 1e-4);
    float x = saturate(1.0 + d / max(edge, 1.0)), lens = x * x * x;
    float2 q = dest.coord() - n * lens * k;
    float4 g = AT(q); g.r = AT(q - n * lens * k * 0.06).r; g.b = AT(q + n * lens * k * 0.06).b;
    float rim = smoothstep(0.86, 1.0, x) * (0.35 + 0.65 * abs(dot(n, normalize(float2(-0.6, 0.8)))));
    return float4(mix(g.rgb, tint.rgb * max(g.a, 0.0), tint.a) + rim * shine * max(g.a, 0.25), max(g.a, rim * shine));
}
float4 miloSelf(sampler s, sampler m, float2 way, float k, float round, destination dest) {
    float2 p = dest.coord(); float4 c = m.sample(m.transform(p)); float x = bright(see(c)) * c.a - 0.5 * c.a;
    return AT(p + (round > 0.5 ? normalize(p + 1e-3) : way) * x * 2.0 * k);
}
float4 miloMelt(sampler s, float4 r, float cell, float k, float seed, destination dest) {
    float2 p = dest.coord(); float x = p.x / cell, a = soft(float2(x, seed)), b = soft(float2(x * 3.1, seed + 4.0));
    return AT(p + float2(0.0, max(k * 1.6 - (a * 0.45 + b * 0.15), 0.0) * r.w));
}
float4 miloWater(sampler s, float level, float amp, float wave, float phase, float fade, destination dest) {
    float2 p = dest.coord(); if (p.y >= level) return AT(p);
    float d = level - p.y, k = saturate(d / wave * 0.5 + 0.2);
    float4 c = AT(float2(p.x + sin((d / wave + phase) * 6.28318 * (1.0 / (0.4 + k))) * amp * k, level + d));
    return c * (1.0 - fade * 0.55) * (1.0 - saturate(d / (wave * 14.0)) * fade);
}

// MARK: Breaking it up

// Square or splintered pieces that fly apart. Each pixel asks the pieces around it which one covers it.
float4 miloShatter(sampler s, float cell, float k, float spread, float spin, float seed, float glass, float fall, destination dest) {
    float2 p = dest.coord(), base = floor(p / cell); float4 out = float4(0.0); float top = -1.0;
    for (int y = -2; y <= 2; y++) for (int x = -2; x <= 2; x++) {
        float2 c = base + float2(x, y), h = h2(c + seed), site = (c + (glass > 0.5 ? mix(float2(0.5), h, 0.85) : float2(0.5))) * cell;
        float z = h1(c * 1.7 + seed + 2.0), mine = saturate(k * 1.5 - z * 0.5);
        if (z < top) continue;
        float2 move = ((h - 0.5) * 3.6 * spread + float2(0.0, -fall * 1.5)) * mine * cell;
        float size = 1.0 - mine * 0.35 * spread, flip = cos(mine * spin * (h.x - 0.5) * 2.0);
        float2 q = turned(p - site - move, -mine * spin * (h.y - 0.5)) / size; q.x /= (abs(flip) < 0.08 ? 0.08 : flip); q += site;
        bool in = glass < 0.5 && all(abs(q - site) <= cell * 0.5);
        if (glass > 0.5) {
            in = true; float mineFar = distance(q, site);
            float2 b = floor(q / cell);
            for (int v = -1; v <= 1; v++) for (int u = -1; u <= 1; u++) { float2 o = b + float2(u, v); if (all(o == c)) continue; if (distance(q, (o + mix(float2(0.5), h2(o + seed), 0.85)) * cell) < mineFar) in = false; }
        }
        if (in) { float4 t = AT(q); if (t.a > 0.0) { top = z; out = float4(t.rgb * mix(1.0, 0.65 + 0.7 * h.x, mine), t.a) * (1.0 - smoothstep(0.75, 1.0, mine)); } }
    }
    return out;
}
float4 miloCracks(sampler s, float cell, float k, float line, float seed, destination dest) {
    float2 p = dest.coord(), g = floor(p / cell), near = float2(0.0); float a = 1e9, b = 1e9;
    for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) { float2 c = g + float2(x, y); float d = distance(p, (c + h2(c + seed)) * cell); if (d < a) { b = a; a = d; near = c; } else if (d < b) b = d; }
    float2 o = (h2(near + seed + 5.0) - 0.5) * k; float4 c = AT(p + o);
    float e = 1.0 - smoothstep(0.0, max(line, 0.5), b - a);
    return float4(c.rgb * (0.85 + 0.3 * h1(near + 2.0)) + e * 0.6 * c.a, c.a);
}
float4 miloSprite(sampler s, float4 r, float cell, float k, float tick, float seed, destination dest) {
    float2 p = dest.coord(), c = floor(p / cell); float n = h1(c + tick * 3.1 + seed);
    if (n > k) return AT(p);
    float2 other = floor((r.xy + h2(c * 1.3 + tick + seed) * r.zw) / cell), f = p - c * cell; if (n < k * 0.3) f.x = cell - f.x;
    float4 t = AT(other * cell + f); return n < k * 0.15 ? float4(t.brg, t.a) : t;
}
float4 miloMosh(sampler s, float cell, float k, float t, destination dest) {
    float2 p = dest.coord(), c = floor(p / cell), m = float2(0.0);
    for (int i = 0; i < 4; i++) m += (float2(soft(c * 0.35 + floor(t) - float(i) + 3.0), soft(c * 0.35 + floor(t) - float(i) + 41.0)) - 0.5) * (1.0 - float(i) * 0.2);
    float on = smoothstep(0.35, 0.6, soft(c * 0.22 + floor(t * 0.5) * 7.0));
    return mix(AT(p), AT(p + m * k * on), 0.25 + 0.75 * on);
}
float4 miloBlocks(sampler s, float cell, float k, float split, float tick, destination dest) {
    float2 p = dest.coord(); float wide = mix(1.5, 6.0, h1(float2(floor(p.y / cell), tick))); float2 c = floor(p / float2(cell * wide, cell));
    float n = h1(c + tick * 1.37); if (n < 0.62) return AT(p);
    float2 o = float2((h1(c + tick + 5.0) - 0.5) * 2.0 * k, (h1(c + tick + 8.0) - 0.5) * k * 0.3); float4 g = AT(p + o);
    g.r = AT(p + o + float2(split, 0.0)).r; g.b = AT(p + o - float2(split, 0.0)).b;
    return n > 0.93 ? float4(g.a - g.rgb, g.a) : g;
}
float4 miloTape(sampler s, float u, float k, float split, float dirt, float t, destination dest) {
    float2 p = dest.coord(); float line = floor(p.y / (2.0 * u)), tick = floor(t * 24.0);
    float jump = (h1(float2(line, tick)) - 0.5) * 5.0 + sin(p.y / u * 0.012 + t * 2.3) * 7.0, band = smoothstep(0.0, 60.0, abs(fract(p.y / u / 1080.0 + t * 0.13) * 1080.0 - 90.0));
    jump += (1.0 - band) * (h1(float2(line, tick + 3.0)) - 0.5) * 120.0;
    float2 q = p + float2(jump * k * u, 0.0); float4 c = AT(q); float3 v = c.rgb;
    v.r = AT(q + float2(split, 0.0)).r; v.b = AT(q - float2(split, 0.0)).b;
    float n = h1(floor(p / u / float2(3.0, 2.0)) + tick), spark = step(0.996 - dirt * 0.01, h1(float2(floor(p.x / u / 26.0), line) + tick));
    v = v * (0.9 + 0.1 * sin(p.y / u * 2.1)) + (n - 0.5) * dirt * 0.25 * c.a + spark * dirt * 0.7 * c.a;
    return float4(max(v, 0.0), c.a);
}
float4 miloSort(sampler s, float2 way, float len, float low, destination dest) {
    float2 p = dest.coord(); float4 c = AT(p); if (c.a < 0.01 || bright(see(c)) < low) return c;
    float gap = len / 14.0; int a = 0, b = 0;
    for (int i = 1; i <= 14; i++) { float4 q = AT(p - way * gap * float(i)); if (q.a < 0.01 || bright(see(q)) < low) break; a = i; }
    for (int i = 1; i <= 14; i++) { float4 q = AT(p + way * gap * float(i)); if (q.a < 0.01 || bright(see(q)) < low) break; b = i; }
    float4 v[12]; float l[12];
    for (int i = 0; i < 12; i++) { float4 q = AT(p + way * gap * mix(-float(a), float(b), float(i) / 11.0)); float x = bright(q.rgb); int j = i; while (j > 0 && l[j - 1] > x) { l[j] = l[j - 1]; v[j] = v[j - 1]; j--; } l[j] = x; v[j] = q; }
    float at = float(a) / max(float(a + b), 1.0) * 11.0; int i = min(int(at), 10);
    return mix(v[i], v[i + 1], at - float(i));
}
float4 miloCode(sampler s, float cell, float k, float t, float4 tint, destination dest) {
    float2 p = dest.coord(), c = floor(p / cell); float n = h1(c), mine = saturate(k * 1.7 - n * 0.7);
    if (mine <= 0.0) return AT(p);
    float drop = mine * mine * (4.0 + 10.0 * h1(float2(c.x, 3.0))) * cell; float2 q = p + float2(0.0, drop), g = floor(q / cell), f = fract(q / cell) * 7.0 - 1.0;
    float4 under = AT((g + 0.5) * cell); int ch = glyphs[int(h1(g + floor(t * 8.0)) * 7.99)];
    float ink = 0.0; if (all(f >= 0.0) && all(f < 5.0)) ink = float((ch >> (int(f.x) + 5 * (4 - int(f.y)))) & 1);
    return float4(mix(tint.rgb, tint.rgb + under.rgb, 0.4) * ink, ink) * under.a * (1.0 - smoothstep(0.7, 1.0, mine));
}

// MARK: Blurs along a path

// Turns, grows and slides at once. `side` says where the trail lies: 0 behind, 0.5 around. With `hot` only light leaves a trail.
float4 miloTrail(sampler s, float2 c, float turn, float grow, float2 slide, float side, float split, float hot, float k, destination dest) {
    float2 p = dest.coord(), d = p - c; float4 sum = float4(0.0); float all = 0.0; const int n = 40; float shift = h1(floor(p)) - 0.5;
    for (int i = 0; i < n; i++) {
        float t = (float(i) + 0.5 + shift * 0.6) / float(n) - side, w = hot > 0.0 ? 1.0 - abs(t) * 0.8 : side == 0.0 ? 1.0 - t * 0.85 : 1.0;
        float4 q = AT(c + turned(d, turn * t) * (1.0 + grow * t) + slide * t);
        if (split > 0.0) { float a = t * (1.0 + split), b = t * (1.0 - split); q.r = AT(c + turned(d, turn * a) * (1.0 + grow * a) + slide * a).r; q.b = AT(c + turned(d, turn * b) * (1.0 + grow * b) + slide * b).b; }
        if (hot > 0.0) q = float4(max(q.rgb - hot * q.a, 0.0), q.a);
        sum += q * w; all += w;
    }
    sum /= all; if (hot <= 0.0) return sum;
    float4 o = AT(p); float3 l = sum.rgb * k; float a = o.a + min(max(l.r, max(l.g, l.b)), 1.0) * (1.0 - o.a);
    return float4(min(o.rgb + l, float3(a)), a);
}
float4 miloStir(sampler s, float scale, float len, float t, destination dest) {
    float2 p = dest.coord(), q = p; float4 sum = float4(0.0); const int n = 24;
    for (int i = 0; i < n; i++) { float a = cloud(float3(q / scale, t), 2) * 12.566; sum += AT(q); q += float2(cos(a), sin(a)) * len / float(n); }
    return sum / float(n);
}
float4 miloStrips(sampler s, float4 r, float cell, float k, float seed, float tall, destination dest) {
    float2 p = dest.coord(); float n = h1(float2(floor((tall > 0.5 ? p.x : p.y) / cell), seed)), m = h1(float2(floor((tall > 0.5 ? p.x : p.y) / cell), seed + 9.0));
    if (n > 0.6) return AT(p);
    float from = tall > 0.5 ? r.y + m * r.w : r.x + m * r.z, x = tall > 0.5 ? p.y : p.x, d = x - from; float2 q = p;
    float y = d > 0.0 ? from + d * (1.0 - k) : x; if (tall > 0.5) q.y = y; else q.x = y;
    return AT(q);
}

// MARK: Edges

static float edge(sampler s, float2 p, float w) {
    float v[8]; const float2 at[8] = { float2(-1, -1), float2(0, -1), float2(1, -1), float2(-1, 0), float2(1, 0), float2(-1, 1), float2(0, 1), float2(1, 1) };
    for (int i = 0; i < 8; i++) { float4 c = AT(p + at[i] * w); v[i] = bright(see(c)) * c.a * 0.8 + c.a * 0.2; }
    return length(float2(v[2] + 2.0 * v[4] + v[7] - v[0] - 2.0 * v[3] - v[5], v[5] + 2.0 * v[6] + v[7] - v[0] - 2.0 * v[1] - v[2]));
}
float4 miloEdges(sampler s, float width, float gain, float4 line, float4 paper, float fill, destination dest) {
    float2 p = dest.coord(); float a = AT(p).a, e = saturate(edge(s, p, width) * gain);
    return float4(mix(paper.rgb * fill, line.rgb, e) * max(a, e * step(0.01, a)), max(fill, e) * a);
}
float4 miloSpark(sampler s, float scale, float k, float width, float gain, float t, float4 tint, destination dest) {
    float2 p = dest.coord(); float glow = 0.0;
    for (int i = 0; i < 3; i++) { float2 o = (float2(cloud(float3(p / scale, t + float(i) * 5.0), 3), cloud(float3(p / scale + 19.0, t + float(i) * 5.0), 3)) - 0.5) * 2.0 * k; glow += pow(saturate(edge(s, p + o, width)), 2.0) * (1.0 - float(i) * 0.25); }
    glow *= gain; float3 l = tint.rgb * glow + max(glow - 0.8, 0.0) * 0.8;
    float4 c = AT(p); float a = c.a + min(max(l.r, max(l.g, l.b)), 1.0) * (1.0 - c.a); return float4(min(c.rgb + l, float3(a)), a);
}
float4 miloContour(sampler s, float count, float width, float phase, float4 a, float4 b, float kind, destination dest) {
    float2 p = dest.coord(); float4 c = AT(p); float x = bright(see(c)) * count + phase, f = fract(x);
    float g = length(float2(bright(see(AT(p + float2(1, 0)))) - bright(see(AT(p - float2(1, 0)))), bright(see(AT(p + float2(0, 1)))) - bright(see(AT(p - float2(0, 1)))))) * 0.5 * count;
    float l = 1.0 - smoothstep(width * 0.5, width * 0.5 + 1.0, min(f, 1.0 - f) / max(g, 1e-4));
    if (kind < 0.5) return float4(a.rgb, 1.0) * l * c.a;                                                        // lines alone
    if (kind < 1.5) return back(mix(b.rgb, a.rgb, clamp(floor(x) / max(count, 1.0), 0.0, 1.0)), 1.0) * c.a;      // flat steps
    return back(mix(b.rgb, a.rgb, abs(fract(x * 0.5) * 2.0 - 1.0)), 1.0) * c.a;                                  // strips
}
float4 miloEmboss(sampler s, float2 way, float k, float grey, destination dest) {
    float2 p = dest.coord(); float4 c = AT(p); float d = (bright(see(AT(p + way))) - bright(see(AT(p - way)))) * k;
    return back(grey > 0.5 ? float3(0.5 - d) : see(c) - d, c.a);
}
// Light on a surface whose height comes from the second picture.
float4 miloRelief(sampler s, sampler m, float2 way, float gap, float k, float shine, float4 light, float4 dark, float alpha, destination dest) {
    float2 p = dest.coord(); float4 c = AT(p);
    float4 a = m.sample(m.transform(p + float2(gap, 0))), b = m.sample(m.transform(p - float2(gap, 0))), u = m.sample(m.transform(p + float2(0, gap))), d = m.sample(m.transform(p - float2(0, gap)));
    float2 g = alpha > 0.5 ? float2(a.a - b.a, u.a - d.a) : float2(bright(see(a)) - bright(see(b)), bright(see(u)) - bright(see(d)));
    float l = -dot(g, way) * k, h = pow(saturate(l), 4.0) * shine;
    return float4(mix(c.rgb, (l > 0.0 ? light.rgb : dark.rgb) * c.a, saturate(abs(l))) + h * light.rgb * c.a, c.a);
}
float4 miloRough(sampler s, sampler m, float scale, float k, float t, destination dest) {
    float2 p = dest.coord(); float a = m.sample(m.transform(p)).a, n = cloud(float3(p / scale, t), 3);
    return AT(p) * smoothstep(-0.04, 0.04, a - 0.5 - (n - 0.35) * k);
}
float4 miloSmooth(sampler s, sampler m, float level, destination dest) { float2 p = dest.coord(); return AT(p) * smoothstep(level - 0.08, level + 0.08, m.sample(m.transform(p)).a); }

float4 miloTypes(sampler s, float cell, float own, float4 ink, float4 paper, destination dest) {
    float2 p = dest.coord(), g = floor(p / cell), f = fract(p / cell) * 7.0 - 1.0; float4 c = AT((g + 0.5) * cell); float l = bright(see(c));
    float on = 0.0; if (l > 0.06 && all(f >= 0.0) && all(f < 5.0)) on = float((glyphs[int(min(l, 0.99) * 8.0)] >> (int(f.x) + 5 * (4 - int(f.y)))) & 1);
    return float4(mix(paper.rgb, own > 0.5 && c.a > 0.0 ? c.rgb / c.a * 1.3 : ink.rgb, on), 1.0) * c.a;
}
float4 miloStuds(sampler s, float cell, float gap, float raise, destination dest) {
    float2 p = dest.coord(), g = floor(p / cell), f = fract(p / cell) - 0.5; float4 c = AT((g + 0.5) * cell);
    float d = max(abs(f.x), abs(f.y)), in = 1.0 - smoothstep(0.5 - gap, 0.52 - gap, d), e = smoothstep(0.28, 0.5 - gap, d);
    return float4(c.rgb * (1.0 + raise * e * sign(f.y - f.x)), c.a) * in;
}
static float ink(float2 p, float cell, float a, float v, float lines) {
    float2 q = turned(p, a) / cell; float r = sqrt(saturate(v));
    if (lines > 0.5) return 1.0 - smoothstep(v * 0.5 - 0.06, v * 0.5 + 0.06, abs(fract(q.y) - 0.5));
    return 1.0 - smoothstep(r * 0.72 - 0.09, r * 0.72 + 0.09, length(fract(q) - 0.5));
}
float4 miloPrint(sampler s, float cell, float angle, float kind, float4 dark, float4 paper, destination dest) {
    float2 p = dest.coord(); float4 o = AT(p), c = AT(turned((floor(turned(p, angle) / cell) + 0.5) * cell, -angle)); float3 v = see(c.a > 0.01 ? c : o);
    if (kind > 1.5) {   // four inks
        float3 w = float3(1.0); float black = 1.0 - max(v.r, max(v.g, v.b)); float3 m = (1.0 - v - black) / max(1.0 - black, 0.01);
        w.r -= ink(p, cell, angle + 0.26, m.r, 0.0); w.g -= ink(p, cell, angle + 1.31, m.g, 0.0); w.b -= ink(p, cell, angle, m.b, 0.0); w *= 1.0 - ink(p, cell, angle + 0.785, black, 0.0);
        return back(w * paper.rgb, o.a);
    }
    return back(mix(paper.rgb, dark.rgb, ink(p, cell, angle, 1.0 - bright(v), kind)), o.a);
}

// MARK: Light

float4 miloCast(sampler s, float2 step, float n, float fade, float4 tint, destination dest) {
    float2 p = dest.coord(); float a = 0.0;
    for (int i = 1; i <= 64; i++) { if (float(i) > n) break; a = max(a, AT(p - step * float(i)).a * (1.0 - fade * float(i) / n)); if (a > 0.995) break; }
    float4 c = AT(p); return c + float4(tint.rgb, 1.0) * a * tint.a * (1.0 - c.a);
}
float4 miloCastRound(sampler s, float2 c, float len, float fade, float4 tint, destination dest) {
    float2 p = dest.coord(), d = p - c; float a = 0.0;
    for (int i = 1; i <= 48; i++) { float t = float(i) / 48.0; a = max(a, AT(c + d / (1.0 + len * t)).a * (1.0 - fade * t)); }
    float4 o = AT(p); return o + float4(tint.rgb, 1.0) * a * tint.a * (1.0 - o.a);
}

// MARK: Repeating

float4 miloCells(sampler s, float4 r, float2 cell, float hex, float turn, float2 shift, float mirror, float seed, destination dest) {
    float2 p = dest.coord(), c, f;
    if (hex > 0.5) {
        float2 h = float2(cell.x, cell.x * 1.7320508), a = (fract(p / h) - 0.5) * h, b = (fract(p / h + 0.5) - 0.5) * h;
        f = dot(a, a) < dot(b, b) ? a : b; c = round((p - f) / h * 2.0);
    } else { c = floor(p / cell + 0.5); f = p - c * cell; }
    float odd = fmod(abs(hex > 0.5 ? c.x : c.x + c.y), 2.0), n = seed > 0.0 ? h1(c + seed) * 2.0 - 1.0 : odd > 0.5 ? -1.0 : 1.0;
    f = turned(f, turn * n) + shift * n; if (mirror > 0.5 && odd > 0.5) f.x = -f.x;
    float2 q = p - (p - c * cell) + f; if (hex > 0.5) q = (c * 0.5) * float2(cell.x, cell.x * 1.7320508) + f;
    q = r.xy + abs(fract((q - r.xy) / r.zw * 0.5) * 2.0 - 1.0) * 0.0 + (1.0 - abs(fract((q - r.xy) / r.zw * 0.5) * 2.0 - 1.0)) * r.zw;   // mirrored past the edge, so no gaps
    return AT(clamp(q, r.xy + 0.5, r.xy + r.zw - 0.5));
}
float4 miloSlip(sampler s, float4 r, float2 by, float mirror, destination dest) {
    float2 q = (dest.coord() - by - r.xy) / r.zw, c = floor(q), f = q - c;
    if (mirror > 0.5) { if (fmod(abs(c.x), 2.0) > 0.5) f.x = 1.0 - f.x; if (fmod(abs(c.y), 2.0) > 0.5) f.y = 1.0 - f.y; }
    return AT(clamp(r.xy + f * r.zw, r.xy + 0.5, r.xy + r.zw - 0.5));
}
float4 miloKaleido(sampler s, float4 r, float2 c, float n, float turn, float zoom, destination dest) {
    float2 d = dest.coord() - c; float w = 3.14159 / max(n, 1.0), a = abs(fmod(atan2(d.y, d.x) + 31.4159 + turn, 2.0 * w) - w); float l = length(d) / zoom;
    float2 q = (c + float2(cos(a + turn), sin(a + turn)) * l - r.xy) / r.zw * 0.5;
    return AT(clamp(r.xy + (1.0 - abs(fract(q) * 2.0 - 1.0)) * r.zw, r.xy + 0.5, r.xy + r.zw - 0.5));
}

// MARK: Depth

float4 miloSolid(sampler s, float4 r, float kind, float3 turn, float size, float depth, float shade, float4 side, destination dest) {
    float2 uv = dest.coord() / size; int k = int(kind + 0.5); float aspect = r.z / max(r.w, 1.0), far = 4.5, pix = 1.2 / size;
    float3 o = float3(0, 0, far), d = normalize(float3(uv, -far)), lamp = normalize(float3(-0.45, 0.65, 0.7));
    // The object turns, so the camera and the lamp turn the other way.
    o.xy = turned(o.xy, -turn.z); d.xy = turned(d.xy, -turn.z); lamp.xy = turned(lamp.xy, -turn.z);
    o.yz = turned(o.yz, -turn.x); d.yz = turned(d.yz, -turn.x); lamp.yz = turned(lamp.yz, -turn.x);
    o.xz = turned(o.xz, turn.y); d.xz = turned(d.xz, turn.y); lamp.xz = turned(lamp.xz, turn.y);
    if (k >= 14) { float fit = max(aspect, 1.0); o *= fit; pix *= fit; }
    float t = 0.0, near = 1e3, at = 0.0; bool hit = false;
    for (int i = 0; i < 80; i++) { float x = solid(o + d * t, k, aspect, depth); if (x < near) { near = x; at = t; } if (x < 0.0012) { hit = true; break; } t += x * 0.9; if (t > far * 2.6) break; }
    float cover = hit ? 1.0 : saturate(1.0 - near / (pix * 1.5)); if (cover <= 0.0) return float4(0.0);
    float3 p = o + d * (hit ? t : at); const float2 e = float2(0.003, 0.0);
    float3 n = normalize(float3(solid(p + e.xyy, k, aspect, depth) - solid(p - e.xyy, k, aspect, depth), solid(p + e.yxy, k, aspect, depth) - solid(p - e.yxy, k, aspect, depth), solid(p + e.yyx, k, aspect, depth) - solid(p - e.yyx, k, aspect, depth)));
    float2 u; float3 m = abs(n); bool plain = false;
    if (k == 2 && m.y < 0.7) u = float2(atan2(p.x, p.z) / 6.28318 + 0.5, p.y / 1.9 + 0.5);
    else if (k == 3) { float3 q = normalize(p); u = float2(atan2(q.x, q.z) / 6.28318 + 0.5, asin(clamp(q.y, -1.0, 1.0)) / 3.14159 + 0.5); }
    else if (k == 4) u = float2(atan2(p.x, p.y) / 6.28318 + 0.5, atan2(p.z, length(p.xy) - 0.75) / 6.28318 + 0.5);
    else if (k >= 14) { u = p.xy / float2(aspect, 1.0) * (k == 14 ? 0.53 : 0.5) + 0.5; plain = m.z < 0.8 || (k == 14 && (n.z < 0.0 || any(u < 0.0) || any(u > 1.0))); if (n.z < 0.0) u.x = 1.0 - u.x; }
    else if (m.z >= m.x && m.z >= m.y) u = float2(n.z < 0.0 ? -p.x : p.x, p.y) * 0.5 / (k == 1 ? float2(min(aspect, 1.6), min(1.0, 1.6 / aspect)) * 0.85 : float2(k == 0 ? 0.8 : k == 13 ? 0.85 : 1.05)) + 0.5;
    else if (m.x >= m.y) u = float2(n.x > 0.0 ? -p.z : p.z, p.y) * 0.5 / (k == 1 ? float2(depth * 0.85, min(1.0, 1.6 / aspect) * 0.85) : float2(k == 0 ? 0.8 : k == 13 ? 0.85 : 1.05)) + 0.5;
    else u = float2(p.x, n.y > 0.0 ? -p.z : p.z) * 0.5 / (k == 1 ? float2(min(aspect, 1.6) * 0.85, depth * 0.85) : float2(k == 0 ? 0.8 : k == 13 ? 0.85 : 1.05)) + 0.5;
    float4 c = AT(clamp(r.xy + saturate(u) * r.zw, r.xy + 0.5, r.xy + r.zw - 0.5)); c += float4(side.rgb, 1.0) * (1.0 - c.a);
    if (plain) { c = float4(side.rgb, 1.0); if (k == 15 && m.z < 0.8 && p.x > -aspect + 0.03) c.rgb = float3(0.8, 0.77, 0.7) * (0.8 + 0.2 * sin(p.z * 260.0)); }
    float l = 0.45 + 0.65 * max(dot(n, lamp), 0.0), g = pow(max(dot(reflect(d, n), lamp), 0.0), 30.0) * 0.35;
    return float4(c.rgb * mix(1.0, l, shade) + g * shade, 1.0) * cover;
}
float4 miloExtrude(sampler s, float2 step, float n, float4 side, float own, float dark, destination dest) {
    float2 p = dest.coord(); float4 c = AT(p); if (c.a > 0.995) return c;
    float4 o = float4(0.0);
    for (int i = 1; i <= 64; i++) { if (float(i) > n) break; float4 q = AT(p - step * float(i)); if (q.a > 0.02) { float3 v = own > 0.5 ? q.rgb : side.rgb * q.a; o += float4(v * (1.0 - dark * (0.35 + 0.65 * float(i) / n)), q.a) * (1.0 - o.a); } if (o.a > 0.99) break; }
    return c + o * (1.0 - c.a);
}
float4 miloCurl(sampler s, float4 r, float2 way, float line, float radius, float4 paper, destination dest) {
    float2 p = dest.coord(); float x = dot(p, way), d = x - line; float4 flat = AT(p), none = float4(0.0);
    #define ALONG(v) AT(p + way * ((v) - x))
    #define PAGE(v) (all(p + way * ((v) - x) >= r.xy) && all(p + way * ((v) - x) <= r.xy + r.zw))
    if (d > radius) return none;
    if (d > 0.0) {
        float a = asin(saturate(d / radius)), high = line + radius * (3.14159 - a), low = line + radius * a;
        if (PAGE(high)) { float4 b = ALONG(high); if (b.a > 0.0) return float4(mix(paper.rgb, b.rgb / b.a, 0.18) * (0.55 + 0.45 * sin(a)), 1.0) * b.a; }
        float4 f = ALONG(low); return float4(f.rgb * (1.0 - 0.5 * d / radius), f.a);
    }
    float over = line + radius * 3.14159 - d;
    if (PAGE(over)) { float4 b = ALONG(over); if (b.a > 0.0) return float4(mix(paper.rgb, b.rgb / b.a, 0.18) * 0.96, 1.0) * b.a; }
    float gone = over - dot(r.xy + r.zw * step(0.0, way), way);   // how far past the end of the page
    return float4(flat.rgb * mix(0.6, 1.0, saturate(gone / (radius * 1.5))), flat.a);
}
float4 miloTunnel(sampler s, float4 r, float size, float twist, float t, float dark, float around, destination dest) {
    float2 p = dest.coord(); float d = max(length(p), 0.5) / size, z = 1.0 / d;
    float2 q = float2(atan2(p.x, p.y) / 6.28318 * around + twist * z * 0.1, z * 0.5 + t);
    q = 1.0 - abs(fract(q * 0.5) * 2.0 - 1.0); float4 c = AT(clamp(r.xy + q * r.zw, r.xy + 0.5, r.xy + r.zw - 0.5));
    return float4(c.rgb * mix(1.0, saturate(d * 1.4), dark), c.a);
}
float4 miloBall(sampler s, float2 c, float radius, float shade, float2 turn, float4 r, destination dest) {
    float2 d = (dest.coord() - c) / radius; float l = dot(d, d); if (l > 1.0) return float4(0.0);
    float3 n = float3(d, sqrt(1.0 - l)), v = n; v.yz = turned(v.yz, turn.y); v.xz = turned(v.xz, turn.x);
    float2 u = float2(atan2(v.x, v.z), asin(clamp(v.y, -1.0, 1.0))) / 3.14159; u = 1.0 - abs(fract(u * 0.5 + 0.25) * 2.0 - 1.0);
    float4 o = AT(clamp(r.xy + u * r.zw, r.xy + 0.5, r.xy + r.zw - 0.5)); float a = saturate((1.0 - sqrt(l)) * radius);
    return float4(o.rgb * mix(1.0, 0.35 + 0.75 * max(dot(n, normalize(float3(-0.5, 0.6, 0.7))), 0.0), shade), o.a) * a;
}

// MARK: Patterns out of nothing

float4 miloPattern(float kind, float cell, float width, float angle, float blur, float phase, float4 a, float4 b, destination dest) {
    float2 p = turned(dest.coord(), -angle) / cell, f = fract(p) - 0.5; int k = int(kind + 0.5); float x = 0.0, w = max(blur, 1.0 / cell);
    if (k == 0) { float2 q = fract(p * 0.5 + 0.25) - 0.5; q = smoothstep(-w * 0.25, w * 0.25, float2(0.25) - abs(q)); x = abs(q.x - q.y); }
    else if (k == 1) { float q = abs(fract(p.x + phase) - 0.5); x = 1.0 - smoothstep(width * 0.5 - w * 0.5, width * 0.5 + w * 0.5, q); }
    else if (k == 2) { float2 q = 0.5 - abs(f); x = 1.0 - smoothstep(width * 0.5 - w * 0.5, width * 0.5 + w * 0.5, min(q.x, q.y)); }
    else if (k == 3) x = 1.0 - smoothstep(width * 0.5 - w * 0.5, width * 0.5 + w * 0.5, length(f));
    else if (k == 4) x = h1(floor(p) + floor(phase * 8.0) * 3.7);
    else if (k == 5) { float2 h = float2(1.0, 1.7320508), q = (fract(p / h) - 0.5) * h, v = (fract(p / h + 0.5) - 0.5) * h; q = abs(dot(q, q) < dot(v, v) ? q : v); float e = 0.5 - max(q.x, q.x * 0.5 + q.y * 0.866025); x = smoothstep(width * 0.5 - w * 0.5, width * 0.5 + w * 0.5, e); }
    else if (k == 6) { float d = sdStar(f, 0.45 * width, 0.45); x = 1.0 - smoothstep(-w * 0.5, w * 0.5, d); }
    else if (k == 7) { float d = sdHeart(f * 1.15 / max(width, 0.1)); x = 1.0 - smoothstep(-w, w, d); }
    else { float q = fract(p.y + 0.35 * sin(p.x * 1.6 + phase * 6.28318) + 0.12 * sin(p.x * 3.7 - phase * 4.0)); x = smoothstep(0.0, 0.12 + w, q) * (1.0 - smoothstep(width, width + 0.12 + w, q)) * (0.55 + 0.45 * sin(q * 9.0)); }
    return mix(float4(b.rgb, 1.0) * b.a, float4(a.rgb, 1.0) * a.a, saturate(x));
}
float4 miloField(float kind, float cell, float t, float hard, float4 a, float4 b, destination dest) {
    float2 p = dest.coord() / cell; int k = int(kind + 0.5); float x = 0.0;
    if (k == 0) x = cloud(float3(p, t), 5);
    else if (k == 1) { float s = 0.5; float3 q = float3(p, t); for (int i = 0; i < 5; i++) { x += s * abs(soft3(q) * 2.0 - 1.0); q = float3(turned(q.xy, 0.5) * 2.05 + 7.7, q.z * 1.3 + 1.9); s *= 0.5; } x *= 1.5; }
    else if (k == 2) { float s = 0.5, last = 1.0; float3 q = float3(p, t); for (int i = 0; i < 5; i++) { float r = 1.0 - abs(soft3(q) * 2.0 - 1.0); r *= r; x += r * s * last; last = r; q = float3(turned(q.xy, 0.5) * 2.05 + 7.7, q.z * 1.3 + 1.9); s *= 0.5; } x *= 1.3; }
    else if (k == 3) { float3 q = float3(p, t); float2 w = float2(cloud(q, 4), cloud(q + 5.2, 4)); x = smoothstep(0.35, 0.75, cloud(float3(p + w * 1.8, t * 0.7), 5)); }
    else if (k == 4 || k == 5) { float n = 9.0, m = 9.0; float2 g = floor(p); for (int y = -1; y <= 1; y++) for (int u = -1; u <= 1; u++) { float2 c = g + float2(u, y), h = h2(c); float d = distance(p, c + 0.5 + 0.42 * sin(t * 2.0 + h * 6.28318)); if (d < n) { m = n; n = d; } else m = min(m, d); } x = k == 4 ? saturate(1.0 - n) : 1.0 - smoothstep(0.0, 0.08, m - n); }
    else if (k == 6) { for (int i = 0; i < 9; i++) { float2 h = h2(float2(i, 3.0)), c = float2(sin(t * (0.5 + h.x) + h.y * 6.28) * 2.6, cos(t * (0.4 + h.y) + h.x * 6.28) * 1.7); float2 d = p - c; x += (0.16 + 0.2 * h.x) / max(dot(d, d), 0.001); } x = smoothstep(0.92, 1.08, x); }
    else if (k == 7) { float2 q = p; for (int i = 0; i < 4; i++) q += 0.6 * float2(sin(q.y * 1.3 + t + float(i) * 1.7), cos(q.x * 1.1 - t * 0.7 + float(i))) ; x = 0.5 + 0.5 * sin(q.x + q.y); }
    else if (k == 8) { float n = cloud(float3(p * 3.0, 1.0), 5), g = cloud(float3(p * 0.6, 4.0), 3); x = smoothstep(0.52, 0.62, n * 0.6 + g * 0.45) * 0.85 + 0.15 * h1(floor(p * 40.0)); }
    else x = h1(floor(p * 12.0) + floor(t * 24.0) * 1.7);
    x = saturate((x - 0.5) * hard + 0.5); return mix(float4(b.rgb, 1.0) * b.a, float4(a.rgb, 1.0) * a.a, x);
}
float4 miloSky(float cell, float size, float speed, float t, float4 tint, float fly, destination dest) {
    float l = 0.0; float2 p = dest.coord();
    for (int i = 0; i < 5; i++) {
        float z = fly > 0.5 ? fract(float(i) / 5.0 + t * speed) : (float(i) + 1.0) / 5.0, k = fly > 0.5 ? mix(6.0, 0.35, z) : 1.0 + float(i) * 0.5, fade = fly > 0.5 ? z * (1.0 - smoothstep(0.85, 1.0, z)) * 1.6 : 1.0 / (1.0 + float(i) * 0.6);
        float2 q = p * k / cell + float(i) * 13.7 + (fly > 0.5 ? float2(0.0) : float2(t * speed * 0.6 / k, 0.0)), g = floor(q), h = h2(g + float(i) * 5.0), c = g + 0.15 + 0.7 * h;
        float d = distance(q, c) * cell / k, r = size * (0.4 + h1(g + 2.0)) * (fly > 0.5 ? z * 1.5 : 1.0);
        l += (exp(-d * d / max(r * r, 0.05)) + 0.25 * exp(-d / max(r * 2.0, 0.1))) * fade * step(0.35, h1(g + 7.0)) * (0.75 + 0.25 * sin(t * 3.0 + h.x * 40.0));
    }
    l = saturate(l); return float4(mix(tint.rgb, float3(1.0), l * 0.5) * l, l);
}
float4 miloBeams(float2 c, float n, float width, float inner, float outer, float turn, float random, float tick, float4 tint, destination dest) {
    float2 d = dest.coord() - c; float a = fract(atan2(d.y, d.x) / 6.28318 + 1.0 + turn) * n, r = length(d), g = floor(a), f = abs(fract(a) - 0.5) * 2.0;
    float h = h1(float2(g, tick)), from = inner * mix(1.0, 0.6 + 0.9 * h, random), w = width * mix(1.0, h * 1.4, random), soft = max(0.03, n / (3.14159 * max(r, 1.0))), x;
    if (random > 0.5) w *= saturate((r - from) / max(outer * 0.6, 1.0));
    x = saturate((min(f + soft, w) - max(f - soft, -w)) / (2.0 * soft));   // how much of this spot the ray covers, so thin tips are as light in a small picture as in a large one
    if (random <= 0.5) x *= smoothstep(inner * 0.9, inner + 1.0, r) * (1.0 - smoothstep(outer * 0.4, outer, r));
    return float4(tint.rgb, 1.0) * x * tint.a;
}
float4 miloFlare(float2 c, float size, float k, float4 tint, float t, destination dest) {
    float2 p = dest.coord(), d = p - c; float r = length(d) / size, a = atan2(d.y, d.x); float3 l = float3(0.0);
    l += tint.rgb * (0.16 / (r * r * 6.0 + 0.05)) + 0.9 * exp(-r * r * 60.0);
    l += tint.rgb * pow(max(0.5 + 0.5 * cos(a * 8.0 + sin(a * 3.0 + t) * 0.6), 0.0), 24.0) * 0.5 / (1.0 + r * 7.0);
    l += tint.rgb * exp(-abs(d.y) / size * 34.0) * exp(-abs(d.x) / size * 1.1) * 0.6;                        // the long streak
    l += float3(1.0, 0.6, 0.3) * smoothstep(0.05, 0.0, abs(r - 0.95)) * 0.10 + float3(0.3, 0.6, 1.0) * smoothstep(0.05, 0.0, abs(r - 1.0)) * 0.10;
    for (int i = 1; i <= 5; i++) { float g = float(i), x = length(p - c * (1.0 - g * 0.42)) / size, w = 0.07 + 0.05 * fract(g * 0.63); l += (0.5 + 0.5 * cos(g * 2.1 + float3(0, 2, 4))) * smoothstep(w, w * 0.7, x) * 0.09; }
    l *= k; float m = saturate(max(l.r, max(l.g, l.b))); return float4(min(l, 1.0), m);
}
float4 miloBolt(float2 a, float2 b, float width, float jag, float scale, float t, float n, float4 tint, destination dest) {
    float2 d = b - a, p = dest.coord() - a; float l = max(length(d), 1.0); d /= l; float x = dot(p, d), y = dot(p, float2(-d.y, d.x)), g = 0.0, core = 0.0;
    float hold = smoothstep(0.0, l * 0.12, x) * smoothstep(0.0, l * 0.12, l - x), in = smoothstep(-width * 3.0, 0.0, x) * smoothstep(-width * 3.0, 0.0, l - x);
    for (int i = 0; i < 4; i++) { if (float(i) >= n) break; float o = (cloud(float3(x / scale, float(i) * 9.1, t + float(i) * 3.3), 5) - 0.5) * 2.0 * jag * hold * (1.0 + float(i) * 0.5), q = abs(y - o) / max(width * (i == 0 ? 1.0 : 0.45), 0.3); core += exp(-q * q * 2.0); g += 0.35 / (1.0 + q * q * 0.25); }
    g *= in; core = saturate(core * in); float3 c = tint.rgb * g + core; float m = saturate(max(c.r, max(c.g, c.b))); return float4(min(c, 1.0), m);
}
float4 miloHorizon(float2 size, float cell, float t, float width, float glow, float4 line, float4 sky, float4 sun, destination dest) {
    float2 p = dest.coord() / size.y; float h = 0.04; float4 o = float4(0.0);
    if (p.y > h) {
        float2 d = p - float2(0.0, h + 0.13); float r = length(d), cut = step(0.35, fract((p.y - h) * 26.0 - 0.1)) + step(h + 0.2, p.y), s = (1.0 - smoothstep(0.215, 0.22, r)) * saturate(cut);
        o = float4(mix(sky.rgb, sky.rgb * 0.15, saturate((p.y - h) * 2.2)), 1.0); o.rgb = mix(o.rgb, mix(line.rgb, sun.rgb, saturate((p.y - h) * 3.0)), s) + sun.rgb * 0.25 * exp(-max(r - 0.2, 0.0) * 9.0);
    } else {
        float z = 0.25 / max(h - p.y, 0.002); float2 q = float2(p.x * z * 4.0, z + t) / cell, f = abs(fract(q) - 0.5); float w = width * (0.02 + 0.02 * z);
        float l = max(1.0 - smoothstep(0.0, w, 0.5 - f.x), 1.0 - smoothstep(0.0, w * 1.6, 0.5 - f.y)), g = max(exp(-(0.5 - f.x) * 9.0), exp(-(0.5 - f.y) * 9.0)) * glow;
        o = float4(sky.rgb * 0.12 + line.rgb * saturate(l + g * 0.5) * exp(-z * 0.10), 1.0);
    }
    return o;
}
float4 miloCorners(float4 r, float4 a, float4 b, float4 c, float4 d, float t, destination dest) {
    float2 u = saturate((dest.coord() - r.xy) / r.zw); u += 0.16 * float2(sin(t + u.y * 4.0), cos(t * 0.8 + u.x * 4.0)) * step(0.0001, t); u = smoothstep(0.0, 1.0, saturate(u));
    return float4(mix(mix(c.rgb, d.rgb, u.x), mix(a.rgb, b.rgb, u.x), u.y), 1.0);
}
float4 miloAir(float cell, float t, float thick, float4 light, float4 dark, destination dest) {
    float2 p = dest.coord() / cell; float a = 0.0, sum = 0.0;
    for (int i = 0; i < 18; i++) { float z = float(i) * 0.14; float3 q = float3(p * (1.0 + z * 0.15) + float2(t * 0.25, 0.0), z + t * 0.15); float d = saturate((cloud(q, 4) - 0.5) * 3.2 * thick); if (d > 0.01) { float l = saturate(0.55 + (cloud(q, 3) - cloud(q + float3(-0.25, 0.35, 0.0), 3)) * 2.6); sum += l * d * 0.35 * (1.0 - a); a += d * 0.35 * (1.0 - a); } if (a > 0.97) break; }
    return float4(mix(dark.rgb, light.rgb, a > 0.0 ? sum / a : 0.0), 1.0) * a;
}

// MARK: Sound, pins

/// Bars with round ends. `s` holds how high each one is. how: style, number, thickness.
float4 miloBars(sampler s, float4 how, float2 size, float2 c, float4 tint, destination dest) {
    float2 p = dest.coord() - c; float n = how.y, x = p.x / size.x + 0.5, y = p.y, cell = size.x / n, k = 1.0;
    if (how.x > 2.5) { float r = length(p); x = abs(atan2(p.x, p.y)) / M_PI_F; y = r - size.x * 0.5; cell = M_PI_F * size.x * 0.5 / n; k = max(r / (size.x * 0.5), 0.2); }
    if (x < 0.0 || x > 1.0) return float4(0.0);
    float at = x * n, i = min(floor(at), n - 1.0), thick = max(cell * how.z * 0.5, 0.5), d;
    if (how.x > 1.5 && how.x < 2.5) {
        float g = clamp(at - 0.5, 0.0, n - 1.0), a = floor(g), f = g - a; f = f * f * (3.0 - 2.0 * f);
        float u = s.sample(s.transform(float2(a + 0.5, 0.5))).r, w = s.sample(s.transform(float2(min(a + 1.0, n - 1.0) + 0.5, 0.5))).r, slope = (w - u) * size.y * 6.0 * (g - a) * (1.0 - g + a) / cell;
        d = abs(y - mix(u, w, f) * size.y) / sqrt(1.0 + slope * slope) - thick * 0.35;
    } else {
        float v = s.sample(s.transform(float2(i + 0.5, 0.5))).r * size.y, h = max(v - thick, 0.0), low = how.x > 0.5 && how.x < 1.5 ? -h : thick, high = how.x > 0.5 && how.x < 1.5 ? h : max(h, thick);
        d = length(float2((at - i - 0.5) * cell * k, y - clamp(y, low, high))) - thick;
    }
    return float4(tint.rgb, 1.0) * saturate(0.5 - d);
}
/// Each pin: where it is, then where it was. Looks for the turn and shift that fit the pins best, the near ones most.
float4 miloPins(sampler s, float4 a, float4 b, float4 c, float4 d, float4 e, float4 f, float4 g, float4 h, float n, float hard, float unit, destination dest) {
    float2 p = dest.coord(), to = float2(0.0), from = float2(0.0); float4 pins[8] = {a, b, c, d, e, f, g, h}; float w[8], all = 0.0;
    for (int i = 0; i < 8; i++) { float2 q = (p - pins[i].xy) / unit; w[i] = float(i) < n ? pow(1.0 / (dot(q, q) + 0.0004), hard) : 0.0; all += w[i]; to += w[i] * pins[i].xy; from += w[i] * pins[i].zw; }
    to /= all; from /= all; float2 t = float2(0.0);
    for (int i = 0; i < 8; i++) { float2 u = pins[i].xy - to, v = pins[i].zw - from; t += w[i] / all * float2(dot(u, v), u.x * v.y - u.y * v.x); }
    float l = length(t); t = l > 1e-4 ? t / l : float2(1.0, 0.0);
    float2 q = p - to; p = from + float2(t.x * q.x - t.y * q.y, t.y * q.x + t.x * q.y);
    return AT(p);
}

}}
