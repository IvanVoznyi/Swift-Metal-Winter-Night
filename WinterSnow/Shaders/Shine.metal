//
//  Shine.metal
//  Stars of light around bright points, like in a photo of street lamps at night.
//  It needs only a picture of small bright points, so it also works in any other project.
//

#include <metal_stdlib>
#include "ShaderTypes.h"
using namespace metal;

struct FullscreenVertex {
    float4 position [[position]];
    float2 uv;
};

constexpr sampler linearClamp(filter::linear, address::clamp_to_edge);

/// Smears the light along one line, to both sides. It runs twice: first with short steps, then
/// with steps nine times as long. 9 + 9 samples then reach as far as 81.
fragment half4 shineStreak(FullscreenVertex in [[stage_in]],
                           constant ShineUniforms &shine [[buffer(BufferIndexShine)]],
                           texture2d<half> source [[texture(TextureIndexSource)]])
{
    float3 sum = 0.0, weights = 0.0;
    for (int i = -4; i <= 4; i++) {
        // Red light bends more than blue light, so the ends of a star have a warm edge.
        float3 weight = exp(-abs(float(i)) * shine.falloff * float3(0.85, 1.0, 1.2));
        sum += weight * float3(source.sample(linearClamp, in.uv + float(i) * shine.stepLength).rgb);
        weights += weight;
    }
    return half4(half3(sum / weights * shine.strength), 1.0h);
}
