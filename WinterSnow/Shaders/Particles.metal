//
//  Particles.metal
//  Dust, bokeh, glints and snowflakes: one vertex function, one fragment function, four shapes.
//
//  Nothing is remembered between frames. The place of a particle follows from its seed and
//  the clock alone, so any moment of the loop can be drawn directly.
//

#include <metal_stdlib>
#include "ShaderTypes.h"
#include "Air.h"
using namespace metal;

struct ParticleVertex {
    float4 position [[position]];
    float2 local;                    // the shape without blur goes from -1 to 1
    float3 light [[flat]];
    float cover [[flat]];            // how much of the background it hides
    float blur [[flat]];             // in the same unit as `local`
    float pixel [[flat]];            // the size of one pixel in `local`
    float2 turn [[flat]];            // only for snowflakes: the direction of its first arm,
    float2 tilt [[flat]];            // how the whole plate leans,
    float2 dice [[flat]];            // and two random angles
    uint shape [[flat]];
    uint kind [[flat]];
};

// MARK: - Motion

/// Four random numbers, 0...1, for one life of one particle.
static float4 randomNumbers(uint seed, uint life)
{
    uint4 v = uint4(seed, life, seed ^ 0x9E3779B9u, life + 0x7F4A7C15u);   // PCG4D
    v = v * 1664525u + 1013904223u;
    v += v.yzxy * v.wxyz;
    v ^= v >> 16u;
    v += v.yzxy * v.wxyz;
    return float4(v >> 8u) / 16777216.0;
}

/// A snowflake glides like a sheet of paper: it leans to one side, slides there, slows down, and
/// comes back. This is the moment inside of this movement, as an angle.
static float swingAngle(const device Particle &particle, float4 random, float seconds)
{
    return 6.28 * (particle.swing * seconds + random.x);
}

/// The way of the swing. x and y in design pixels, z as a part of the depth.
static float3 swingOffset(const device Particle &particle, float4 random, float seconds)
{
    if (particle.swing == 0.0) return 0.0;
    float angle = swingAngle(particle, random, seconds);
    float width = 6.0 / particle.swing;                  // slow swings are wide ones
    float direction = 6.28 * random.y;                   // seen from above
    float2 side = float2(cos(direction), sin(direction));
    float2 ground = side * sin(angle);
    if (random.w > 0.65) ground += float2(-side.y, side.x) * cos(angle);     // these fall in a spiral
    // The way is a bowl: deepest in the middle, higher at both ends.
    return width * float3(ground.x, 0.22 * cos(2.0 * angle), 0.004 * ground.y);
}

/// Where the particle is, `seconds` after the middle of its life. In design pixels from the
/// centre of the picture; z is the depth. `moment` is the same time as a part of the loop.
static float3 pointOnPath(const device Particle &particle, constant SnowUniforms &uniforms,
                          float3 velocity, float3 middle, float4 random,
                          float seconds, float moment, texture3d<float> flow)
{
    float3 p = middle + velocity * seconds;

    // Gusts depend on the place, so neighbours are carried together, and the smoke around them too.
    float3 gust = airflow(p / float3(540.0, 540.0, 1.0), moment, flow);

    // Flutter is private: every particle has its own rhythm.
    float3 rhythm = float3(1.3, 1.7, 0.9) * (0.7 + 0.8 * random.zwx);
    float3 start = 6.28 * random.wzy;
    float3 flutter = sin(rhythm * seconds + start) + 0.45 * sin(2.7 * rhythm * seconds + start.yzx);

    float strength = uniforms.chaos * particle.agility;
    p.xy += strength * (38.0 * gust.xy + 17.0 * flutter.xy);
    p.z *= 1.0 + 0.10 * min(strength, 1.5) * flutter.z;

    float3 swing = uniforms.swing * swingOffset(particle, random, seconds);
    p.xy += swing.xy;
    p.z *= 1.0 + swing.z;
    return p;
}

/// Two short dips in the light and then a rest, like a heart. 0 is full light, 1 is the deepest dip.
static float heartbeat(float seconds, float4 random)
{
    float beat = fract(seconds * mix(0.8, 1.5, random.z) + random.w);
    float first = (beat - 0.30) / 0.10, second = (beat - 0.58) / 0.085;
    return exp(-first * first) + 0.6 * exp(-second * second);
}

/// Perspective. The camera always looks at the point in focus, so depth 1 does not move with it.
static float2 project(float3 p, constant SnowUniforms &uniforms)
{
    float scale = 1.0 / p.z;
    return 0.5 * uniforms.viewportSize + uniforms.unit * (p.xy * scale + uniforms.camera * (1.0 - scale));
}

/// Everything about one particle at this moment that does not depend on how we draw it.
struct Flight {
    float3 velocity, start;
    float4 random;
    float age, seconds;
    float depth;
    float2 center;                   // pixels
    float dip;                       // the heartbeat of a circle
    float3 light;
    bool visible;
};

static Flight findFlight(const device Particle &particle, constant KindStyle &style,
                         constant SnowUniforms &uniforms, texture3d<float> flow)
{
    Flight now;
    // Which life is it, and how much of it is over? The last life of the loop is followed
    // by the first one, exactly where the clock starts again.
    float clock = uniforms.loopPosition * float(particle.lives) + particle.phase;
    now.age = fract(clock);
    uint life = uint(clock) % particle.lives;
    float lifetime = uniforms.loopDuration / float(particle.lives);
    now.seconds = (now.age - 0.5) * lifetime;
    now.random = randomNumbers(particle.seed, life);

    // The middle of the journey is spread evenly over the picture and a margin around it.
    // Without the margin, the side where the wind comes from is empty.
    float2 picture = uniforms.viewportSize / uniforms.unit;
    now.velocity = particle.velocity * uniforms.wind + float3(uniforms.breeze * style.drift, 0.0);
    float2 margin = (0.5 * abs(now.velocity.xy) * lifetime + particle.radius
                     + 40.0 * particle.agility * uniforms.chaos) / particle.depth + uniforms.aperture;
    float2 place = float2(mix(particle.spanX.x, particle.spanX.y, now.random.x), now.random.y);
    float2 middle = mix(-margin, picture + margin, place) - 0.5 * picture;
    now.start = float3(middle * particle.depth, particle.depth);
    float3 p = pointOnPath(particle, uniforms, now.velocity, now.start, now.random, now.seconds,
                           uniforms.loopPosition, flow);
    p.z = max(p.z, 0.3);
    now.depth = p.z;
    now.center = project(p, uniforms);

    now.dip = particle.kind == ParticleKindBokeh ? uniforms.pulse * heartbeat(now.seconds, now.random) : 0.0;
    float3 color = particle.tint < 0.5 ? mix(style.colors.first, style.colors.second, 2.0 * particle.tint)
                                       : mix(style.colors.second, style.colors.third, 2.0 * particle.tint - 1.0);
    float fade = smoothstep(0.0, 0.22, now.age) * (1.0 - smoothstep(0.78, 1.0, now.age));
    now.light = color * particle.brightness * fade * (1.0 - min(0.88 * now.dip, 0.95));

    // The seed is a fixed lot number. Only the particles below the limit are shown.
    now.visible = float(particle.seed >> 8u) / 16777216.0 < style.amount;
    return now;
}

/// The place on the screen where this particle was some time ago.
static float2 centerBefore(const device Particle &particle, Flight now, float time,
                           constant SnowUniforms &uniforms, texture3d<float> flow)
{
    float3 p = pointOnPath(particle, uniforms, now.velocity, now.start, now.random, now.seconds - time,
                           uniforms.loopPosition - time / uniforms.loopDuration, flow);
    p.z = max(p.z, 0.3);
    return project(p, uniforms);
}

/// How a thin plate stands in space.
struct Pose {
    float tumble;                    // the angle of the plate. At 0 we see its whole face
    float facing;                    // 1 is the whole face, 0 the thin side
    float2 hinge;                    // the plate turns around this line on the screen
};

static Pose findPose(const device Particle &particle, Flight now, constant SnowUniforms &uniforms)
{
    Pose pose;
    pose.tumble = particle.spin * now.seconds + 6.28 * now.random.w;
    // It leans to the side it slides to, so both use the same angle.
    if (particle.swing > 0.0) {
        pose.tumble += 0.6 * uniforms.swing * sin(swingAngle(particle, now.random, now.seconds));
    }
    pose.facing = particle.spin == 0.0 ? 1.0 : abs(cos(pose.tumble));
    float angle = 6.28 * now.random.z;
    pose.hinge = float2(cos(angle), sin(angle));
    return pose;
}

/// From pixels to the coordinates of the GPU, where y points up.
static float4 onScreen(float2 position, constant SnowUniforms &uniforms)
{
    return float4(position / uniforms.viewportSize * float2(2, -2) + float2(-1, 1), 0, 1);
}

vertex ParticleVertex particleVertex(uint vertexID [[vertex_id]],
                                     uint instanceID [[instance_id]],
                                     constant SnowUniforms &uniforms [[buffer(BufferIndexUniforms)]],
                                     constant KindStyle *styles [[buffer(BufferIndexPalette)]],
                                     const device Particle *particles [[buffer(BufferIndexParticles)]],
                                     texture3d<float> flow [[texture(TextureIndexFlow)]],
                                     texture2d<float> smoke [[texture(TextureIndexSource)]])
{
    const device Particle &particle = particles[instanceID];
    Flight now = findFlight(particle, styles[particle.kind], uniforms, flow);
    float2 center = now.center;

    // The smoke of this slice was drawn before the particle, but half of it lies in front of it.
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    float haze = smoke.sample(smooth, center / uniforms.viewportSize, level(0)).a * min(uniforms.collisions, 1.5);

    // The lens. A point that is not in focus becomes a disc of this radius.
    float blur = particle.softness * uniforms.aperture * uniforms.unit * abs(1.0 - 1.0 / now.depth);
    float radius = particle.radius * uniforms.unit / now.depth * (1.0 - 0.06 * now.dip);
    blur += 0.12 * haze * radius;            // the drops spread the light a little

    // A plate that turns in space looks narrower: by the cosine of its angle.
    Pose pose = findPose(particle, now, uniforms);
    float2 halfSize = radius * float2(1.0, particle.stretch * mix(0.16, 1.0, pose.facing));
    float2 axis = pose.hinge;

    if (particle.stretch < 1.0) {   // a splinter: smear it along its way, like a camera does
        constexpr float shutter = 0.03;   // seconds
        float2 way = center - centerBefore(particle, now, shutter, uniforms, flow);
        float distance = length(way);
        axis = normalize(way + 0.001);
        halfSize.x += 0.5 * distance;
    }

    // Nothing may be smaller than a pixel, or it flickers. The light pays for the extra area.
    float2 solid = max(halfSize, 1.0);
    float2 drawn = solid + blur;
    float spread = (halfSize.x * halfSize.y) / (drawn.x * drawn.y);

    float2 corner = float2(vertexID & 1, vertexID >> 1) * 2.0 - 1.0;
    float2 offset = corner * drawn;
    float2 position = center + float2(offset.x * axis.x - offset.y * axis.y,
                                      offset.x * axis.y + offset.y * axis.x);

    float flash = particle.spin == 0.0 ? 1.0 : 0.45 + 2.2 * pow(pose.facing, 10.0);
    float air = exp(-0.10 * max(now.depth - 1.0, 0.0)) * (1.0 - 0.45 * haze);
    // Physics says `spread`. The root keeps blurred lights visible, as in a long exposure.
    float3 light = now.light * flash * air * pow(spread, 0.55);

    ParticleVertex out = {};
    // Particles that are not shown go behind the camera's back.
    out.position = now.visible ? onScreen(position, uniforms) : float4(-2, -2, 0, 1);
    out.local = corner * drawn / solid;
    out.light = light;
    out.cover = 1.0 - exp(-1.6 * max3(light.r, light.g, light.b));
    out.pixel = 1.0 / sqrt(solid.x * solid.y);
    out.blur = blur * out.pixel;
    out.shape = particle.shape;
    out.kind = particle.kind;
    if (particle.kind == ParticleKindSnowflake) {
        // Inside of its own plane, the flake also turns slowly like a wheel.
        float wheel = 6.28 * now.random.x + 0.5 * particle.spin * now.seconds;
        float2 turn = float2(cos(wheel), sin(wheel));
        out.local = float2(out.local.x * turn.x + out.local.y * turn.y,
                           out.local.y * turn.x - out.local.x * turn.y);
        out.turn = float2(axis.x * turn.x - axis.y * turn.y, axis.y * turn.x + axis.x * turn.y);
        out.tilt = float2(-axis.y, axis.x) * sin(pose.tumble);
        out.dice = 6.28 * now.random.yz;
    }
    return out;
}

// MARK: - Shapes

/// 1 inside of the shape, 0 outside. `edge` is the distance in `local`, 1 at the border.
static float softEdge(float edge, float blur, float pixel)
{
    float width = blur + 0.75 * pixel;
    return 1.0 - smoothstep(max(1.0 - width, 0.0), 1.0 + width, edge);
}

/// Light needs no order, but a gold disc also covers the blue behind it. So alpha hides the
/// background, and the light is added on top.
static half4 glow(ParticleVertex in, float amount, float cover)
{
    return half4(half3(in.light * amount), half(in.cover * cover));
}

static half4 dust(ParticleVertex in)
{
    return glow(in, softEdge(length(in.local), in.blur, in.pixel), 0.0);
}

static half4 bokeh(ParticleVertex in)
{
    float distance = length(in.local);
    float amount = softEdge(distance, in.blur, in.pixel);
    // A lens collects a little more light at the rim, and the disc is never quite even.
    float sharp = 1.0 - saturate(2.0 * in.blur);
    float rim = 0.22 * sharp * smoothstep(0.55, 0.95, distance);
    float shading = 0.92 + rim + 0.14 * (in.local.x - in.local.y) / (1.0 + in.blur);
    return glow(in, amount * shading, 0.85 * amount);
}

/// A splinter of ice: a rounded box that gets weaker towards both ends, like a streak of light.
static half4 glint(ParticleVertex in)
{
    float2 p = abs(in.local);
    float box = pow(p.x * p.x * p.x + p.y * p.y * p.y, 1.0 / 3.0);
    float amount = softEdge(box, max(in.blur, 0.45), in.pixel);
    return glow(in, amount * amount * (1.0 - 0.8 * min(p.x * p.x, 1.0)), 0.0);
}

// MARK: - Snowflakes

/// One of the pictures from Crystals.metal, lit like a piece of clear ice.
static half4 snowflake(ParticleVertex in, texture2d_array<float> crystals)
{
    // Six arms never grow equally long. Two slow waves around the centre make some shorter.
    float angle = atan2(in.local.y, in.local.x);
    float uneven = 1.0 + 0.07 * sin(angle + in.dice.x) + 0.05 * sin(2.0 * angle + in.dice.y);
    float2 p = in.local * uneven;

    // A smaller copy of the picture is a blurred copy. Four samples hide its large pixels.
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);
    float size = 0.5 * float(crystals.get_width());
    float copy = log2(max(size * max(in.pixel, 0.45 * in.blur), 1.0));
    float4 ice = 0.0;
    for (int i = 0; i < 4; i++) {
        float2 step = float2(i & 1, i >> 1) - 0.5;
        float2 uv = 0.5 + 0.5 * (p + step * (0.6 * in.pixel + 0.9 * in.blur));
        ice += 0.25 * crystals.sample(smooth, uv, in.shape, level(copy));
    }
    // Far out of focus, every shape becomes a round disc.
    float cover = ice.r * softEdge(length(p), in.blur, in.pixel), height = ice.g;
    float2 slope = ice.ba * 2.0 - 1.0;

    // Clear ice lets the light through where it is flat, and bends it towards us at each edge.
    float edge = saturate(2.6 * length(slope));
    float body = 0.16 + 0.55 * height * height;

    // Every slope is a small mirror. It flashes when it leans exactly between us and the light.
    float2 lean = float2x2(in.turn.x, in.turn.y, -in.turn.y, in.turn.x) * slope + in.tilt;
    float2 toLight = lean - float2(-0.35, -0.45);
    float mirror = exp(-14.0 * dot(toLight, toLight));

    float amount = cover * (body + 1.5 * edge * edge + 1.6 * mirror * edge);
    return glow(in, amount, 0.8 * min(amount, 1.0));
}

/// All kinds go through one function, so near and far particles of every kind can be mixed freely.
fragment half4 particleFragment(ParticleVertex in [[stage_in]],
                                texture2d_array<float> crystals [[texture(TextureIndexCrystals)]])
{
    switch (in.kind) {
        case ParticleKindBokeh:     return bokeh(in);
        case ParticleKindGlint:     return glint(in);
        case ParticleKindSnowflake: return snowflake(in, crystals);
        default:                    return dust(in);
    }
}

// MARK: - Wakes: what the snow does to the smoke

struct WakeVertex {
    float4 position [[position]];
    float2 local;                    // the particle is at 0, its way lies behind it on the x axis
    float way [[flat]];              // the length of this way. 1 is `reach`
    float2 axis [[flat]];
    float reach [[flat]];            // how far the smoke feels the particle, in design heights
    float strength [[flat]];
    float3 light [[flat]];
};

struct Wake {
    float4 push [[color(0)]];        // x, y: the shift of the smoke. z: how open it is. w: the rim
    float4 lamp [[color(1)]];
};

/// The same flight as in `particleVertex`, but the square covers the way of the last moment.
vertex WakeVertex wakeVertex(uint vertexID [[vertex_id]],
                             uint instanceID [[instance_id]],
                             constant SnowUniforms &uniforms [[buffer(BufferIndexUniforms)]],
                             constant KindStyle *styles [[buffer(BufferIndexPalette)]],
                             const device Particle *particles [[buffer(BufferIndexParticles)]],
                             texture3d<float> flow [[texture(TextureIndexFlow)]])
{
    const device Particle &particle = particles[instanceID];
    WakeVertex out = {};
    out.position = float4(-2, -2, 0, 1);
    if (particle.kind == ParticleKindDust) return out;       // too light to move any smoke

    Flight now = findFlight(particle, styles[particle.kind], uniforms, flow);
    if (!now.visible) return out;

    //                                   dust, circle, splinter, snowflake
    constexpr float reaches[]   = {0.0, 4.0, 7.0, 4.0};      // in radii of the particle
    constexpr float strengths[] = {0.0, 0.5, 0.3, 0.9};
    constexpr float glows[]     = {0.0, 0.10, 0.03, 0.05};
    float reach = reaches[particle.kind] * particle.radius * uniforms.unit / now.depth;
    float2 way = now.center - centerBefore(particle, now, 0.8, uniforms, flow);
    float distance = length(way);
    float2 axis = normalize(way + 0.001);

    float2 corner = float2(vertexID & 1, vertexID >> 1);
    float2 offset = float2(mix(-distance - reach, reach, corner.x), mix(-reach, reach, corner.y));
    out.position = onScreen(now.center + float2(offset.x * axis.x - offset.y * axis.y,
                                                offset.x * axis.y + offset.y * axis.x), uniforms);
    out.local = offset / reach;
    out.way = distance / reach;
    out.axis = axis;
    out.reach = reach / (uniforms.unit * 540.0);
    out.strength = strengths[particle.kind] * uniforms.collisions * smoothstep(0.0, 0.2, now.age)
                 * (1.0 - smoothstep(0.8, 1.0, now.age));
    out.light = now.light * glows[particle.kind] * uniforms.collisions;
    return out;
}

fragment Wake wakeFragment(WakeVertex in [[stage_in]])
{
    // The nearest point of the way, and how long ago the particle was there: 0 now, 1 the oldest.
    float behind = clamp(-in.local.x, 0.0, in.way);
    float time = behind / max(in.way, 0.001);
    float2 away = in.local + float2(behind, 0.0);
    float distance = length(away) / mix(0.5, 1.0, time);     // a wake gets wider with time
    float border = saturate(1.0 - distance * distance);
    float strength = in.strength * border * (1.0 - time) * (1.0 - time);   // the smoke closes again

    // Open in the middle, and the smoke from there is piled up at the rim.
    float open = exp(-7.0 * distance * distance);
    float rim = exp(-22.0 * (distance - 0.62) * (distance - 0.62));
    float2 push = away * open * 1.2 * in.reach;

    Wake out;
    out.push = strength * float4(push.x * in.axis.x - push.y * in.axis.y,
                                 push.x * in.axis.y + push.y * in.axis.x, open, 1.3 * rim);
    float glow = saturate(1.0 - dot(in.local, in.local));    // light has no wake
    out.lamp = float4(in.light * glow * glow * glow, 0.0);
    return out;
}

// MARK: - Stars

struct StarVertex {
    float4 position [[position]];
    float2 local;
    float3 light [[flat]];
};

/// One small point of light in the centre of each snowflake that flashes right now.
/// Shine.metal turns the points into stars. The other kinds get none.
vertex StarVertex starVertex(uint vertexID [[vertex_id]],
                             uint instanceID [[instance_id]],
                             constant SnowUniforms &uniforms [[buffer(BufferIndexUniforms)]],
                             constant KindStyle *styles [[buffer(BufferIndexPalette)]],
                             const device Particle *particles [[buffer(BufferIndexParticles)]],
                             texture3d<float> flow [[texture(TextureIndexFlow)]])
{
    const device Particle &particle = particles[instanceID];
    StarVertex out = {};
    out.position = float4(-2, -2, 0, 1);
    if (particle.kind != ParticleKindSnowflake) return out;

    Flight now = findFlight(particle, styles[particle.kind], uniforms, flow);
    if (!now.visible) return out;

    // Ice is like a small mirror: it flashes only while its flat side looks at us.
    float flash = pow(findPose(particle, now, uniforms).facing, 24.0);
    float blur = particle.softness * uniforms.aperture * abs(1.0 - 1.0 / now.depth);
    float sharp = exp(-4.0 * blur * now.depth / particle.radius);     // a soft flake has no hard star
    float air = exp(-0.25 * max(now.depth - 1.0, 0.0));

    // The point has the same size on every screen, as a part of the picture.
    float radius = 0.006 * min(uniforms.viewportSize.x, uniforms.viewportSize.y);
    out.local = float2(vertexID & 1, vertexID >> 1) * 2.0 - 1.0;
    out.position = onScreen(now.center + out.local * radius, uniforms);
    out.light = 6.0 * now.light * flash * sharp * air;
    return out;
}

fragment half4 starFragment(StarVertex in [[stage_in]])
{
    float falloff = saturate(1.0 - dot(in.local, in.local));
    return half4(half3(in.light * falloff * falloff), 1.0h);
}

// MARK: - Backdrop

struct FullscreenVertex {
    float4 position [[position]];
    float2 uv;
};

/// Stretches a small smoke picture over the scene: behind, between and in front of the particles.
fragment half4 backdropFragment(FullscreenVertex in [[stage_in]],
                                texture2d<half> smoke [[texture(TextureIndexSource)]])
{
    constexpr sampler smooth(filter::linear, address::clamp_to_edge);
    return smoke.sample(smooth, in.uv);
}
