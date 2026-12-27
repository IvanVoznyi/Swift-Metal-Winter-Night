/// How many particles of each kind. 1 is the normal number, 2 is the largest.
struct SnowAmounts: Equatable, Sendable {
    var dust: Float = 1
    var bokeh: Float = 1
    var glints: Float = 1
    var snowflakes: Float = 1
}

/// Everything you can tune without touching the shaders. 1 is the normal strength.
struct SnowConfiguration: Equatable, Sendable {
    var colors = SnowColors.golden
    var amounts = SnowAmounts()

    var speed: Float = 1
    var brightness: Float = 1
    var bloom: Float = 1
    /// How strong the stars on the snowflakes are.
    var shine: Float = 1

    var isGlowOn = true
    var isShineOn = true
    /// Uses the extra brightness of an HDR screen. It needs more power.
    var isHDROn = false

    /// How far the particles travel in one life. 0 lets them float in place.
    var wind: Float = 1
    /// A steady wind for everything: right and down, in design pixels per second.
    var breeze: SIMD2<Float> = .zero
    /// Gusts and flutter. 0 gives straight paths.
    var chaos: Float = 1
    /// Snowflakes glide from side to side like paper. 0 lets them sink straight down.
    var swing: Float = 1

    /// The big circles beat like a heart: two short dips in the light, then a rest. 0 is steady light.
    var pulse: Float = 1

    /// Blur in front of and behind the focus. 0 makes everything sharp.
    var blur: Float = 1
    /// A slow movement of the camera, which shows the depth. 0 is a tripod.
    var cameraSway: Float = 1
    /// Density of the smoke.
    var smoke: Float = 1
    /// Snow cuts wakes into the smoke and lights it up, and smoke veils the snow. 0 is off.
    var collisions: Float = 1

    var isPaused = false
}

// MARK: - Themes

extension SnowConfiguration {
    /// Another theme, but the three switches stay as they are.
    func keepingSwitches(of other: SnowConfiguration) -> SnowConfiguration {
        var copy = self
        copy.isGlowOn = other.isGlowOn
        copy.isShineOn = other.isShineOn
        copy.isHDROn = other.isHDROn
        return copy
    }

    /// A cold night: blue ice flies down to the right in a strong, steady wind.
    static let arcticWind = SnowConfiguration(
        colors: .ice,
        amounts: SnowAmounts(dust: 2, bokeh: 0.5, glints: 2, snowflakes: 1.8),
        bloom: 0.6, breeze: [210, 135], chaos: 0.35, swing: 0.6, pulse: 0.6, blur: 0.4, cameraSway: 0.5, smoke: 1)

    /// Golden lights and snowflakes float slowly in deep blue smoke.
    static let goldenNight = SnowConfiguration(colors: .golden)
}
