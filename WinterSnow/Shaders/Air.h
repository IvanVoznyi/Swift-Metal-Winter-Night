//
//  Air.h
//  One air for everything. Smoke and snow ask the same function, so they are carried together.
//

#ifndef Air_h
#define Air_h

#include <metal_stdlib>

constexpr metal::sampler repeating(metal::filter::linear, metal::address::repeat);

/// Where the air pushes at this place, about -1...1 in each direction. `place` is measured in
/// heights of the design (540 pixels); z is the depth. The whirls travel to the right and down.
static inline float3 airflow(float3 place, float loop, metal::texture3d<float> flow)
{
    return flow.sample(repeating, place * metal::float3(0.5, 0.5, 0.3) + metal::float3(-1, -1, 1) * loop, metal::level(0)).xyz;
}

#endif
