//
//  Bloom.metal
//  Soft glow: a progressive downsample / upsample chain, then tone mapping.
//

#include <metal_stdlib>
#include "ShaderTypes.h"
using namespace metal;

struct FullscreenVertex {
    float4 position [[position]];
    float2 uv;
};

constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);

vertex FullscreenVertex fullscreenVertex(uint vertexID [[vertex_id]])
{
    float2 uv = float2((vertexID << 1) & 2, vertexID & 2);
    return { float4(uv * float2(2, -2) + float2(-1, 1), 0, 1), uv };
}

/// Samples `source` at an offset given in texels.
struct Tap {
    texture2d<half> source;
    float2 uv;
    float2 texelSize;
    half3 operator()(float x, float y) const {
        return source.sample(linearClamp, uv + texelSize * float2(x, y)).rgb;
    }
};

/// 13-tap filter: stable under motion, so tiny moving particles do not make the glow shimmer.
fragment half4 bloomDownsample(FullscreenVertex in [[stage_in]],
                               constant BloomUniforms &bloom [[buffer(BufferIndexBloom)]],
                               texture2d<half> source [[texture(TextureIndexSource)]])
{
    Tap tap = { source, in.uv, bloom.texelSize };

    half3 color = tap(0, 0) * 0.125h;
    color += (tap(-1, -1) + tap(1, -1) + tap(-1, 1) + tap(1, 1)) * 0.125h;
    color += (tap(-2, 0) + tap(2, 0) + tap(0, -2) + tap(0, 2)) * 0.0625h;
    color += (tap(-2, -2) + tap(2, -2) + tap(-2, 2) + tap(2, 2)) * 0.03125h;

    return half4(color, 1.0h);
}

fragment half4 bloomUpsample(FullscreenVertex in [[stage_in]],
                             constant BloomUniforms &bloom [[buffer(BufferIndexBloom)]],
                             texture2d<half> source [[texture(TextureIndexSource)]])
{
    Tap tap = { source, in.uv, bloom.texelSize };

    half3 color = tap(0, 0) * 4.0h;
    color += (tap(-1, 0) + tap(1, 0) + tap(0, -1) + tap(0, 1)) * 2.0h;
    color += tap(-1, -1) + tap(1, -1) + tap(-1, 1) + tap(1, 1);
    return half4(color / 16.0h * half(bloom.strength), 1.0h);
}

/// Squeezes any light into what the screen can show. Up to 1, both kinds of screen get the same
/// picture. Only stronger light uses the extra brightness of an HDR screen.
static float3 toneMap(float3 light, float headroom)
{
    float3 normal = 1.0 - exp(-light);
    float3 over = max(light - 1.0, 0.0);
    return normal + (headroom - 1.0) * over * over / (over * over + 8.0);
}

fragment half4 compositeFragment(FullscreenVertex in [[stage_in]],
                                 constant BloomUniforms &bloom [[buffer(BufferIndexBloom)]],
                                 texture2d<half> scene [[texture(TextureIndexSource)]],
                                 texture2d<half> glow [[texture(TextureIndexBloom)]],
                                 texture2d<half> shine [[texture(TextureIndexShine)]])
{
    float3 color = float3(scene.sample(linearClamp, in.uv).rgb);
    color += float3(glow.sample(linearClamp, in.uv).rgb) * bloom.strength;
    color += float3(shine.sample(linearClamp, in.uv).rgb);
    color = toneMap(color * bloom.exposure, bloom.headroom);

    // Half a step of noise hides banding in the dark glow.
    float noise = fract(52.9829189 * fract(dot(in.position.xy, float2(0.06711056, 0.00583715))));
    // One display step in linear light: the slope of the sRGB curve, which is steep near black.
    float3 displayStep = max(2.2 * pow(max(color, 0.0), 0.545), 0.077) / 255.0;
    color += (noise - 0.5) * displayStep;
    return half4(half3(max(color, 0.0)), 1.0h);
}
