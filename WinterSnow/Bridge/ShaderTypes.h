//
//  ShaderTypes.h
//  The Swift <-> Metal bridge.
//
//  This one header is compiled twice: by the Metal compiler (from the .metal files)
//  and by Swift (through the bridging header). Both sides therefore agree on the
//  memory layout of every struct and on every buffer / texture index.
//

#ifndef ShaderTypes_h
#define ShaderTypes_h

#ifdef __METAL_VERSION__
#define NS_ENUM(_type, _name) enum _name : _type _name; enum _name : _type
typedef metal::int32_t EnumBackingType;
#else
#import <Foundation/Foundation.h>
typedef NSInteger EnumBackingType;
#endif

#include <simd/simd.h>

typedef NS_ENUM(EnumBackingType, BufferIndex) {
    BufferIndexUniforms  = 0,
    BufferIndexParticles = 1,
    BufferIndexBloom     = 2,
    BufferIndexPalette   = 3,   // the colours of the smoke, or the styles of the particles
    BufferIndexSmoke     = 4,
    BufferIndexShine     = 5,
    BufferIndexWater     = 6,   // the next three only while the crystals grow
    BufferIndexFreeWater = 7,
    BufferIndexRecipes   = 8
};

typedef NS_ENUM(EnumBackingType, TextureIndex) {
    TextureIndexSource = 0,
    TextureIndexBloom  = 1,
    TextureIndexNoise  = 2,
    TextureIndexFlow   = 3,
    TextureIndexWake   = 4,
    TextureIndexLamps  = 5,
    TextureIndexShine  = 6,
    TextureIndexCrystals = 7
};

typedef NS_ENUM(EnumBackingType, ParticleKind) {
    ParticleKindDust      = 0,
    ParticleKindBokeh     = 1,
    ParticleKindGlint     = 2,
    ParticleKindSnowflake = 3
};

/// The honeycomb in which the snowflakes grow.
typedef NS_ENUM(EnumBackingType, CrystalSize) {
    CrystalSizeCells    = 110,   // from the centre to the border
    CrystalSizeArm      = 94,    // a crystal is finished when its arms are this long
    CrystalSizeColumns  = 112,   // the piece that we keep, rounded up to blocks of 8
    CrystalSizeRows     = 56,
    CrystalSizeCrystals = 12
};

/// The weather in which one snowflake grows.
typedef struct {
    float water;                 // in the air at the start, 0...1. More water: more twigs
    float frost;                 // what the ice gets in each step. More frost: more solid
    float laterFrost;            // the same, after the flake has fallen into other air
    float change;                // how long the arms are at this moment. 1 is never
} CrystalRecipe;

/// Constants for one frame.
typedef struct {
    vector_float2 viewportSize;  // pixels
    vector_float2 camera;        // how far the camera has moved, in design pixels
    vector_float2 breeze;        // a steady wind: right and down, in design pixels per second
    float unit;                  // one design pixel (of 960 x 540), in real pixels
    float loopPosition;          // 0..<1, the clock
    float loopDuration;          // seconds
    float wind;                  // multiplies every velocity
    float chaos;                 // multiplies gusts and flutter
    float aperture;              // the size of the blur, in design pixels
    float smoke;                 // density
    float pulse;                 // how strongly the big circles beat
    float collisions;            // how strongly snow and smoke disturb each other
    float swing;                 // how far the snowflakes glide from side to side
} SnowUniforms;

/// The part of the space that one smoke picture shows.
typedef struct {
    float nearest;               // depth, like for the particles
    float farthest;
    float night;                 // 1 adds the light behind all smoke, 0 leaves it transparent
    int steps;                   // stops on each line of sight
} SmokeUniforms;

/// Three colours in linear RGB. A particle picks one between them.
typedef struct {
    vector_float3 first;
    vector_float3 second;
    vector_float3 third;
} Palette;

/// What all particles of one kind have in common. It may change in every frame.
typedef struct {
    Palette colors;
    float amount;                // 0...1, the share that is drawn
    float drift;                 // the share of the breeze that this kind feels
} KindStyle;

/// One particle of any kind. Written once by Swift, then only read.
/// Lengths are in design pixels. Depth 1 is in focus, 2 is twice as far away.
typedef struct {
    vector_float3 velocity;      // per second: right, down, away from us
    vector_float2 spanX;         // the part of the width where it may be born, 0...1
    float brightness;            // may be larger than 1
    float tint;                  // 0...1, the place in the palette
    float radius;
    float stretch;               // height / width. Below 1 it is a splinter that leaves a streak
    float depth;
    float agility;               // how strongly the gusts carry it
    float spin;                  // radians per second
    float phase;                 // 0..<1, so that the lives do not all start together
    unsigned int lives;          // lives per loop: a whole number, or the loop has a seam
    unsigned int seed;
    unsigned int kind;           // ParticleKind
    unsigned int shape;          // for snowflakes: which picture
    float swing;                 // swings per second. 0 falls without swinging
    float softness;              // how much the lens blurs it. 0 is always sharp
} Particle;

typedef struct {
    vector_float2 texelSize;     // of the source texture
    float strength;
    float exposure;
    float headroom;              // the brightest light of the screen. 1 is normal white
} BloomUniforms;

/// One pass along one line of a star.
typedef struct {
    vector_float2 stepLength;    // from one sample to the next, as a part of the picture
    float falloff;               // how fast the light gets weaker along the line
    float strength;
} ShineUniforms;

#endif
