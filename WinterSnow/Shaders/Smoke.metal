//
//  Smoke.metal
//  Smoke with a real third dimension: we walk through a block of noise along each line of sight
//  and collect light. Drawn into a small texture, because smoke has no fine detail.
//

#include <metal_stdlib>
#include "ShaderTypes.h"
#include "Air.h"
using namespace metal;

struct FullscreenVertex {
    float4 position [[position]];
    float2 uv;
};

// MARK: - The block of noise, made once at the start

static float hash(int3 cell)
{
    uint3 v = uint3(cell) * 1664525u + 1013904223u;   // PCG3D
    v.x += v.y * v.z;  v.y += v.z * v.x;  v.z += v.x * v.y;
    v ^= v >> 16u;
    v.x += v.y * v.z;
    return float(v.x >> 8u) / 16777216.0;
}

/// Smooth random hills, 0...1. After `period` cells the same hills come again.
static float tilingNoise(float3 p, int period)
{
    int3 cell = int3(floor(p));
    float3 f = p - floor(p);
    f = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);

    float sum = 0.0;
    for (int corner = 0; corner < 8; corner++) {
        int3 step = int3(corner & 1, (corner >> 1) & 1, corner >> 2);
        float3 weight = mix(1.0 - f, f, float3(step));
        sum += weight.x * weight.y * weight.z * hash((cell + step) % period);
    }
    return sum;
}

kernel void bakeNoise(texture3d<float, access::write> block [[texture(TextureIndexNoise)]],
                      uint3 position [[thread_position_in_grid]])
{
    float3 p = (float3(position) + 0.5) / float(block.get_width());
    float value = 0.0, weight = 0.533;
    for (int period = 4; period <= 32; period *= 2) {   // four layers, each finer and weaker
        value += weight * tilingNoise(p * float(period), period);
        weight *= 0.5;
    }
    block.write(float4(value), position);
}

/// Three different fields from one block: read it at three places that are far apart.
static float3 hills(float3 p, texture3d<float> noise)
{
    return float3(noise.sample(repeating, p, level(0)).r,
                  noise.sample(repeating, p.yzx + 0.37, level(0)).r,
                  noise.sample(repeating, p.zxy + 0.71, level(0)).r);
}

/// Turns the noise into wind. Air cannot pile up or vanish: what flows into a place must flow out
/// again. The curl of any smooth field has this property, so it gives whirls and never a drain.
kernel void bakeFlow(texture3d<float> noise [[texture(TextureIndexNoise)]],
                     texture3d<float, access::write> block [[texture(TextureIndexFlow)]],
                     uint3 position [[thread_position_in_grid]])
{
    float3 p = (float3(position) + 0.5) / float(block.get_width());
    constexpr float h = 0.05;                // wide, so only the large hills count
    float3 dx = hills(p + float3(h, 0, 0), noise) - hills(p - float3(h, 0, 0), noise);
    float3 dy = hills(p + float3(0, h, 0), noise) - hills(p - float3(0, h, 0), noise);
    float3 dz = hills(p + float3(0, 0, h), noise) - hills(p - float3(0, 0, h), noise);
    float3 curl = float3(dy.z - dz.y, dz.x - dx.z, dx.y - dy.x);
    block.write(float4(3.0 * curl, 0.0), position);
}

// MARK: - Walking through the smoke

/// Large billows with fine threads in them. The block repeats, so a shift by whole blocks per
/// loop ends where it began. A negative shift carries the smoke to the right and down.
/// `bank` is high where a whole cloud bank lies, and low in the clear air between two of them.
static float shape(float3 p, float bank, float loop, texture3d<float> noise)
{
    float billows = noise.sample(repeating, p + float3(-1, -1, 0) * loop).r;
    float threads = noise.sample(repeating, p * float3(2, 3, 2) + float3(-3, -2, 1) * loop).r;
    float thick = smoothstep(0.40, 0.80, billows + 0.7 * (bank - 0.5));
    return 0.015 + thick * smoothstep(0.22, 0.80, threads + 0.30 * thick);
}

/// How much light is inside of the smoke here? Very wide noise, so bright and dark places
/// follow each other over the whole picture, near and far, and slowly change.
static float innerLight(float3 p, float loop, texture3d<float> noise)
{
    float3 place = p * float3(0.6, 0.6, 0.5) + float3(0.3, 0.7, 0);
    float glow = noise.sample(repeating, place + float3(0, 0, -1) * loop).r;
    return smoothstep(0.40, 0.76, glow);
}

fragment half4 smokeFragment(FullscreenVertex in [[stage_in]],
                             constant SnowUniforms &uniforms [[buffer(BufferIndexUniforms)]],
                             constant Palette &colors [[buffer(BufferIndexPalette)]],
                             constant SmokeUniforms &slice [[buffer(BufferIndexSmoke)]],
                             texture3d<float> noise [[texture(TextureIndexNoise)]],
                             texture3d<float> flow [[texture(TextureIndexFlow)]],
                             texture2d<float> wakes [[texture(TextureIndexWake)]],
                             texture2d<float> lamps [[texture(TextureIndexLamps)]])
{
    // What the snow of this slice does to the smoke at this pixel.
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float4 wake = wakes.sample(smooth, in.uv);
    float3 lamp = lamps.sample(smooth, in.uv).rgb;
    float opened = max(1.0 - wake.z, 0.08) + wake.w;

    // 1 is the height of the design, 540 pixels. Smoke that was pushed here came from the side.
    float2 screen = (in.uv - 0.5) * uniforms.viewportSize / (uniforms.unit * 540.0) - wake.xy;
    float2 camera = uniforms.camera / 540.0;
    float loop = uniforms.loopPosition;
    // Each step is a bit longer than the one before: far away, small differences do not matter.
    float growth = pow(slice.farthest / slice.nearest, 1.0 / float(slice.steps));

    float3 collected = 0.0;
    float clear = 1.0;                       // how much of the light behind still reaches us
    float depth = slice.nearest;
    for (int i = 0; i < slice.steps; i++) {
        float stepLength = depth * (growth - 1.0);
        // Lines of sight spread out, so far smoke is smaller and moves less.
        float3 place = float3((screen - camera) * depth + camera, depth);
        float3 p = place * float3(0.42, 0.50, 0.42);

        // The air stretches the smoke more and more. Two copies take turns: while one is
        // invisible, it starts again. The offset lets every place start at another moment.
        float3 push = airflow(place, loop, flow) * (0.10 + 0.14 * uniforms.chaos);
        float phase = fract(5.0 * loop + 0.4 * push.z);
        float other = fract(phase + 0.5);
        float share = abs(1.0 - 2.0 * phase);
        float bank = noise.sample(repeating, p * float3(0.4, 0.5, 0.9) + float3(0, 0.3, 1) * float3(0, 1, loop)).r;
        float thickness = mix(shape(p - push * (phase - 0.5), bank, loop, noise),
                              shape(p - push * (other - 0.5), bank, loop, noise), share);
        // Thin near the lens, or it would hide the snow behind it.
        thickness *= smoothstep(0.2, 3.2, depth) * opened;

        // Smoke on the way to the light puts this point into shadow. Light also bounces from
        // drop to drop, so deep inside it does not get black: the second, slower curve.
        float3 toLight = p - push * mix(phase - 0.5, other - 0.5, share) + float3(-0.03, -0.07, 0.05);
        float cover = smoothstep(0.42, 0.80, noise.sample(repeating, toLight + float3(-1, -1, 0) * loop).r);
        float shadow = max(exp(-3.2 * cover), 0.45 * exp(-0.8 * cover));
        // A thin edge has too few drops to send much light to us.
        float body = 1.0 - 0.6 * exp(-9.0 * thickness);

        // Every region has its own mixture of the two dark colours.
        float mixture = noise.sample(repeating, p * 0.5 + float3(0.4, 0, 0) + float3(0, 0, 1) * loop).r;
        float region = smoothstep(0.35, 0.65, mixture);
        float3 color = mix(colors.first, colors.second, region) * (0.02 + 0.06 * shadow)
                     + colors.third * 0.52 * innerLight(p, loop, noise) * shadow * body
                     + lamp;

        float absorbed = 1.0 - exp(-thickness * uniforms.smoke * 3.4 * stepLength);
        collected += clear * absorbed * color;
        clear *= 1.0 - absorbed;
        depth += stepLength;
    }
    float3 night = mix(colors.first, colors.second, 0.5) * 0.02 * slice.night;
    return half4(half3(collected + clear * night), half(1.0 - clear));
}
