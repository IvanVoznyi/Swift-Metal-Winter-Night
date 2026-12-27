import simd

/// All particles in one list, sorted from far to near. The vertex shader moves them; this file
/// only rolls the dice.
struct SnowField {
    private(set) var particles: [Particle] = []

    private var random = SeededGenerator(seed: 2024)

    /// There are more particles than we normally draw, so `SnowAmounts` can go up to this number.
    static let reserve: Float = 2

    init() {
        add(6400, .dust) { $0.makeDust() }
        add(300, .bokeh) { $0.makeBokeh() }
        add(1500, .glint) { $0.makeGlint() }
        add(200, .snowflake) { $0.makeSnowflake() }
        // Far ones first, because a near disc covers what is behind it.
        particles.sort { $0.depth > $1.depth }
    }

    private mutating func add(_ count: Int, _ kind: ParticleKind, _ make: (inout SnowField) -> Particle) {
        for _ in 0..<count {
            var particle = make(&self)
            particle.kind = UInt32(kind.rawValue)
            particle.phase = value(0, 1)
            particle.seed = random.next()
            particles.append(particle)
        }
    }

    /// The part of the list that lies between two depths.
    func range(nearest: Float, farthest: Float) -> Range<Int> {
        let start = particles.firstIndex { $0.depth <= farthest } ?? particles.count
        let end = particles.firstIndex { $0.depth <= nearest } ?? particles.count
        return start..<end
    }

    /// A random number. A `power` above 1 makes small results common and large ones rare.
    private mutating func value(_ low: Float, _ high: Float, power: Float = 1) -> Float {
        low + (high - low) * pow(Float.random(in: 0..<1, using: &random), power)
    }

    private mutating func spin(_ low: Float, _ high: Float) -> Float {
        value(low, high) * (Bool.random(using: &random) ? 1 : -1)
    }

    /// One rule for every kind, so all of them are mixed from the lens to the far distance.
    private mutating func anyDepth() -> Float {
        value(0.6, 6.5, power: 1.25)
    }

    // MARK: - The four kinds

    /// Fine snow, down to points that are smaller than a pixel. Sizes are chosen on the screen and
    /// then multiplied by the depth, so the far distance is full of tiny points of many sizes.
    private mutating func makeDust() -> Particle {
        var dust = Particle()
        if value(0, 1) < 0.8 {       // sharp points, near and very far
            dust.depth = anyDepth()
            dust.radius = value(0.35, 2.2, power: 6) * dust.depth
            dust.brightness = value(0.2, 6, power: 3) * dust.depth.squareRoot()
            dust.softness = 0
        } else {                     // pale specks out of focus
            dust.depth = value(0.6, 2.6)
            dust.radius = value(0.8, 3, power: 2)
            dust.brightness = value(0.03, 0.35, power: 2.5)
            dust.softness = value(0.2, 0.8)
        }
        dust.tint = value(0, 1, power: 0.45)
        dust.velocity = [value(-10, 10), value(8, 34), value(-0.03, 0.03)]
        dust.spanX = [0, 1]
        dust.stretch = 1
        dust.agility = value(0.2, 0.6)
        dust.lives = UInt32.random(in: 5...8, using: &random)
        return dust
    }

    /// Round lights at every distance. Most have a clean edge, like in a real lens; some are soft.
    private mutating func makeBokeh() -> Particle {
        var disc = Particle()
        disc.depth = anyDepth()
        disc.radius = value(4, 21, power: 1.4) * disc.depth.squareRoot()
        disc.spanX = [0, 1]
        if value(0, 1) < 0.22 {      // the bright ones, mostly on the left
            disc.brightness = value(0.8, 4.5, power: 1.3)
            disc.spanX = [0, 0.4]
        } else {                     // the pale crowd
            disc.brightness = value(0.05, 0.8, power: 2.4)
        }
        if disc.depth < 1 {          // close to the lens: huge, so it must be weak
            disc.brightness *= pow(disc.depth, 5)
        }
        disc.tint = value(0, 1)
        disc.softness = value(0.02, 1.3, power: 1.7)
        disc.velocity = [value(-16, 16), value(-10, 18), value(-0.05, 0.05)]
        disc.stretch = 1
        disc.agility = value(0.3, 0.8)
        disc.lives = UInt32.random(in: 3...6, using: &random)
        return disc
    }

    /// Splinters of ice in the gusts. They are so fast that we see streaks.
    private mutating func makeGlint() -> Particle {
        var glint = Particle()
        glint.depth = anyDepth()
        glint.brightness = value(0.3, 7, power: 2.6)
        glint.tint = value(0, 1)
        glint.velocity = [value(-70, 130), value(-40, 110), value(-0.10, 0.10)]
        glint.spanX = [0, 1]
        glint.radius = value(1.6, 5, power: 2.5) * glint.depth.squareRoot()
        glint.stretch = value(0.35, 0.8)
        glint.softness = value(0, 0.6)
        glint.agility = value(1.4, 3.2)
        glint.spin = spin(1.5, 7)
        glint.lives = UInt32.random(in: 8...13, using: &random)
        return glint
    }

    /// From large flakes in front of us to tiny ones far away. How a flake falls follows from its
    /// shape: a lacy star is mostly air, so it sinks slowly in wide swings. A solid plate is faster.
    private mutating func makeSnowflake() -> Particle {
        var flake = Particle()
        flake.brightness = value(0.35, 4, power: 1.6)
        flake.tint = value(0, 1)
        let shape = Int.random(in: 0..<Crystals.count, using: &random)
        let isClump = shape >= Crystals.recipes.count
        let weight = isClump ? 0.8 : Float(shape) / Float(Crystals.recipes.count - 1)   // 0 lacy, 1 solid
        flake.shape = UInt32(shape)
        flake.velocity = [value(-20, 26), value(12, 28) + 28 * weight, value(-0.08, 0.08)]
        flake.swing = value(0.20, 0.32) + 0.22 * weight
        flake.spanX = [0, 1]
        flake.radius = value(12, 30, power: 1.6)
        flake.stretch = 1
        flake.depth = anyDepth()
        flake.softness = value(0.05, 0.6, power: 2)
        flake.agility = value(0.9, 1.5) - 0.5 * weight
        flake.spin = spin(0.15, 0.7)
        flake.lives = UInt32.random(in: 4...7, using: &random)
        return flake
    }
}

/// SplitMix64. The system generator cannot be seeded, and we want the same snow in every run.
private struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
