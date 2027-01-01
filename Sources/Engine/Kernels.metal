#include <CoreImage/CoreImage.h>
using namespace metal;

static float hash21(float2 p) {
    p = fract(p * float2(123.34, 456.21));
    p += dot(p, p + 45.32);
    return fract(p.x * p.y);
}

extern "C" { namespace coreimage {

// Repeats the image forever, flipping every second tile when mirror is on. r = x, y, width, height.
float4 miloTile(sampler s, float4 r, float mirror, destination dest) {
    float2 p = (dest.coord() - r.xy) / r.zw, c = floor(p), f = p - c;
    if (mirror > 0.5) {
        if (fmod(abs(c.x), 2.0) > 0.5) f.x = 1.0 - f.x;
        if (fmod(abs(c.y), 2.0) > 0.5) f.y = 1.0 - f.y;
    }
    float2 q = clamp(f * r.zw, float2(0.5), r.zw - 0.5);
    return s.sample(s.transform(r.xy + q));
}

float4 miloLens(sampler s, float2 halfSize, float k, destination dest) {
    float2 p = dest.coord();
    float r2 = dot(p, p) / dot(halfSize, halfSize);
    return s.sample(s.transform(p * (1.0 + k * r2)));
}

float4 miloWave(sampler s, float amp, float wavelength, float phase, destination dest) {
    float2 p = dest.coord();
    return s.sample(s.transform(p + float2(amp * sin(p.y / wavelength * 6.28318 + phase), 0.0)));
}

float4 miloGlitch(sampler s, float amount, float block, float split, float tick, destination dest) {
    float2 p = dest.coord();
    float row = floor(p.y / block);
    float n = hash21(float2(row, tick));
    float shift = n > 0.7 ? (hash21(float2(row + 7.0, tick)) - 0.5) * 2.0 * amount : 0.0;
    float4 g = s.sample(s.transform(p + float2(shift, 0.0)));
    float4 r = s.sample(s.transform(p + float2(shift + split, 0.0)));
    float4 b = s.sample(s.transform(p + float2(shift - split, 0.0)));
    return float4(r.r, g.g, b.b, max(g.a, max(r.a, b.a)));
}

// Adds light on top of a picture. Where nothing is underneath, the light brings only as much opacity as it is bright.
float4 miloLight(sample_t light, sample_t under, float k) {
    float3 l = max(light.rgb * k, 0.0);
    float a = under.a + min(max(l.r, max(l.g, l.b)), 1.0) * (1.0 - under.a);
    return float4(min(under.rgb + l, float3(a)), a);
}

float4 miloKey(sample_t s, float3 key, float tolerance, float softness) {
    float3 c = s.a > 0.0 ? s.rgb / s.a : s.rgb;
    float d = distance(c - dot(c, float3(0.299, 0.587, 0.114)), key - dot(key, float3(0.299, 0.587, 0.114)));
    return s * smoothstep(tolerance, tolerance + max(softness, 0.001), d);
}

// Keeps what is brighter than a level, judged the way the eye sees it.
float4 miloLuma(sample_t s, float level, float softness) {
    float3 c = linear_to_srgb(s.a > 0.0 ? s.rgb / s.a : s.rgb);
    return s * smoothstep(level, level + max(softness, 0.001), dot(c, float3(0.2126, 0.7152, 0.0722)));
}

// Blocks drop out one after another. Halfway through, the ones that are left also jump sideways and lose their colours.
float4 miloDissolve(sampler s, float amount, float block, float jump, float split, float tick, float seed, destination dest) {
    float2 p = dest.coord(), cell = floor(p / float2(block * 2.0, block));
    float row = floor(p.y * 4.0 / block), force = sin(amount * 3.14159);
    float order = hash21(cell + seed) * 0.7 + hash21(float2(row + seed, cell.x)) * 0.3;
    float keep = smoothstep(amount - 0.02, amount + 0.02, order * 0.96 + 0.02);
    float moved = hash21(cell + tick * 1.7 + seed) > 0.5 ? (hash21(cell.yx + tick + seed) - 0.5) * 2.0 * jump * force : 0.0;
    float2 q = p + float2(moved, 0.0), apart = float2(split * force, 0.0);
    float4 r = s.sample(s.transform(q + apart)), g = s.sample(s.transform(q)), b = s.sample(s.transform(q - apart));
    return float4(r.r, g.g, b.b, max(g.a, max(r.a, b.a))) * keep;
}

float4 miloParticles(float cell, float radius, float2 drift, float twinkle, float t, destination dest) {
    float light = 0.0;
    for (int layer = 0; layer < 3; layer++) {
        float depth = 1.0 + float(layer) * 0.6, size = cell / depth;
        float2 p = dest.coord() - drift * t / depth, base = floor(p / size);
        for (int y = -1; y <= 1; y++) for (int x = -1; x <= 1; x++) {
            float2 c = base + float2(x, y);
            float seed = hash21(c + float(layer) * 17.0);
            float2 centre = (c + float2(seed, hash21(c.yx + 3.7))) * size;
            float glow = mix(1.0, 0.5 + 0.5 * sin(t * 3.0 + seed * 40.0), twinkle);
            light += (1.0 - smoothstep(0.0, radius / depth, distance(p, centre))) * glow / depth;
        }
    }
    light = saturate(light);
    return float4(light);
}

// Moves both neighbours along the motion between them. flow is in pixels of its own small image.
float4 miloFlow(sampler a, sampler b, sampler flow, float2 size, float2 flowSize, float2 direction, float phase, destination dest) {
    float2 p = dest.coord();
    float2 f = flow.sample(flow.transform(p / size * flowSize)).xy * size / flowSize;
    f *= direction;
    float4 ca = a.sample(a.transform(clamp(p - f * phase, float2(0.5), size - 0.5)));
    float4 cb = b.sample(b.transform(clamp(p + f * (1.0 - phase), float2(0.5), size - 0.5)));
    return mix(ca, cb, phase);
}

}}
