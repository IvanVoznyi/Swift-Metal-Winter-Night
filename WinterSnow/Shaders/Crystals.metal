//
//  Crystals.metal
//  Grows snowflakes out of cold air. This happens once, when the app starts.
//
//  The air is a honeycomb of cells with water in it. A cell with 1 or more is ice. The model is
//  from C. Reiter, "A local cellular model for snow crystal growth" (2005).
//

#include <metal_stdlib>
#include "ShaderTypes.h"
using namespace metal;

// MARK: - The honeycomb

constant int2 neighbours[6] = { {1, 0}, {-1, 0}, {0, 1}, {0, -1}, {1, -1}, {-1, 1} };

/// A snowflake is the same 12 times, so we only keep one piece: 0 <= y <= x. This finds the cell
/// of our piece that has the same water as `cell`.
static int2 fold(int2 cell)
{
    int3 a = abs(int3(cell, cell.x + cell.y));
    int largest = max3(a.x, a.y, a.z), smallest = min3(a.x, a.y, a.z);
    return int2(a.x + a.y + a.z - largest - smallest, smallest);
}

static bool isInside(int2 cell) { return cell.y <= cell.x && cell.x + cell.y <= CrystalSizeCells; }

/// The place of a cell in the buffer.
static uint indexOf(int2 cell, uint crystal)
{
    return (crystal * CrystalSizeRows + uint(cell.y)) * CrystalSizeColumns + uint(cell.x);
}

// MARK: - Growing

/// Step 1: which water is still free? Ice, and the air that touches ice, hold their water.
kernel void findFreeWater(const device float *water [[buffer(BufferIndexWater)]],
                          device float *freeWater [[buffer(BufferIndexFreeWater)]],
                          uint3 position [[thread_position_in_grid]])
{
    int2 cell = int2(position.xy);
    if (!isInside(cell)) return;
    float own = water[indexOf(cell, position.z)];
    bool held = own >= 1.0;
    for (int i = 0; i < 6 && !held; i++) {
        int2 next = fold(cell + neighbours[i]);
        held = isInside(next) && water[indexOf(next, position.z)] >= 1.0;
    }
    freeWater[indexOf(cell, position.z)] = held ? 0.0 : own;
}

/// Step 2: free water spreads to its neighbours, and held water grows by a little frost.
kernel void growCrystal(device float *water [[buffer(BufferIndexWater)]],
                        const device float *freeWater [[buffer(BufferIndexFreeWater)]],
                        constant CrystalRecipe *recipes [[buffer(BufferIndexRecipes)]],
                        uint3 position [[thread_position_in_grid]])
{
    int2 cell = int2(position.xy);
    CrystalRecipe recipe = recipes[position.z];
    if (cell.x + cell.y >= CrystalSizeCells || !isInside(cell)) return;    // the border never changes
    // No free water at a cell of the arm means that the ice has arrived there.
    if (freeWater[indexOf(int2(CrystalSizeArm, 0), position.z)] == 0.0) return;
    int turningPoint = int(recipe.change * float(CrystalSizeArm));
    bool isLater = freeWater[indexOf(int2(turningPoint, 0), position.z)] == 0.0;

    float around = 0.0;
    for (int i = 0; i < 6; i++) {
        int2 next = fold(cell + neighbours[i]);
        around += isInside(next) ? freeWater[indexOf(next, position.z)] : recipe.water;
    }
    uint index = indexOf(cell, position.z);
    float own = freeWater[index];
    float frost = own == 0.0 ? (isLater ? recipe.laterFrost : recipe.frost) : 0.0;
    water[index] += 0.5 * (around / 6.0 - own) + frost;
}

// MARK: - From cells to a picture

struct Ice {
    float cover;                     // 0 is air, 1 is ice
    float height;                    // how thick it is, 0...1
    float2 slope;                    // how the surface leans
};

/// How thick the ice of one cell is. Real plates are not flat: a ridge runs along each arm and
/// between the arms, and every change of the weather leaves a ring.
static float heightOf(int2 cell, float amount, float thickest, uint crystal)
{
    float growth = pow(saturate((amount - 1.0) / max(thickest, 0.05)), 0.6);
    float distance = float(cell.x + cell.y);                       // from the centre, in rings of cells
    float arm = float(cell.y), gap = float(cell.x - cell.y);
    float ridge = exp(-0.12 * arm * arm) + 0.6 * exp(-0.10 * gap * gap);
    float ring = sin(distance * 0.33 + 2.2 * sin(distance * 0.071 + float(crystal)));
    return 0.25 + 0.30 * growth + 0.30 * ridge + 0.15 * smoothstep(0.3, 0.9, ring);
}

/// The ice at one point of a crystal whose arms go almost to 1. A soft brush over the cells
/// around hides the honeycomb.
static Ice iceAt(float2 p, uint crystal, const device float *water)
{
    Ice ice = { 0.0, 0.0, 0.0 };
    if (length(p) > 1.0) return ice;
    constexpr float cells = float(CrystalSizeCells) * 0.9;
    float2 center = p * cells;
    int row = int(round(center.y * 2.0 / sqrt(3.0)));
    int column = int(round(center.x - 0.5 * float(row)));
    float thickest = water[indexOf(int2(0), crystal)] - 1.0;

    float total = 0.0;
    for (int y = -3; y <= 3; y++) {
        for (int x = -3; x <= 3; x++) {
            int2 cell = int2(column + x, row + y);
            float2 away = float2(cell.x + 0.5 * cell.y, cell.y * 0.5 * sqrt(3.0)) - center;
            float weight = exp(-1.1 * dot(away, away));
            total += weight;
            int2 same = fold(cell);
            if (!isInside(same)) continue;
            float amount = water[indexOf(same, crystal)];
            if (amount < 1.0) continue;
            float height = heightOf(same, amount, thickest, crystal);
            ice.cover += weight;
            ice.height += weight * height;
            ice.slope += weight * height * away * 2.2;       // the derivative of the brush
        }
    }
    ice.cover /= total;
    ice.height /= total;
    ice.slope /= total;
    return ice;
}

/// The first pictures show one crystal each. The last ones are clumps: crystals that met on their
/// way down and stick together. In nature they are more common than a perfect star.
kernel void bakeCrystals(const device float *water [[buffer(BufferIndexWater)]],
                         texture2d_array<float, access::write> pictures [[texture(TextureIndexCrystals)]],
                         uint3 position [[thread_position_in_grid]])
{
    float2 p = (float2(position.xy) + 0.5) / float(pictures.get_width()) * 2.0 - 1.0;
    uint layer = position.z;
    Ice ice;
    if (layer < CrystalSizeCrystals) {
        ice = iceAt(p, layer, water);
    } else {
        ice = { 0.0, 0.0, 0.0 };
        for (uint piece = 0; piece < 5; piece++) {
            float4 dice = fract(sin(float(layer * 5 + piece) * float4(12.99, 78.23, 37.72, 53.11)) * 43758.5);
            float angle = 6.28 * (float(piece) / 5.0 + 0.15 * dice.x);
            float2 center = (piece == 0 ? 0.08 : 0.42) * float2(cos(angle), sin(angle));
            float size = mix(0.36, 0.52, dice.y);
            // Each piece is turned, and tilted, which makes it narrow in one direction.
            float turn = 6.28 * dice.z, narrow = mix(0.45, 1.0, dice.w);
            float2x2 rotate = float2x2(cos(turn), -sin(turn), sin(turn), cos(turn));
            Ice part = iceAt(rotate * (p - center) / (size * float2(1.0, narrow)), (layer * 7 + piece * 5) % CrystalSizeCrystals, water);
            part.slope = transpose(rotate) * part.slope + part.cover * 0.5 * (dice.xy - 0.5);
            ice.height = ice.height * (1.0 - 0.5 * part.cover) + 0.6 * part.height;
            ice.slope = mix(ice.slope, part.slope, 0.7 * part.cover);
            ice.cover = max(ice.cover, part.cover);
        }
    }
    pictures.write(float4(ice.cover, saturate(ice.height), 0.5 + 0.5 * clamp(ice.slope, -1.0, 1.0)),
                   position.xy, layer);
}
