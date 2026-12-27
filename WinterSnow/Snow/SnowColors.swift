import CoreGraphics
import simd

/// Three colours that a kind of particle can have. Written as hex numbers, like in a design tool.
struct SnowPalette: Equatable, Sendable {
    var first: SIMD3<Float>
    var second: SIMD3<Float>
    var third: SIMD3<Float>

    init(_ first: UInt32, _ second: UInt32, _ third: UInt32) {
        self.first = Self.linear(first)
        self.second = Self.linear(second)
        self.third = Self.linear(third)
    }

    /// One colour for all.
    init(_ color: UInt32) { self.init(color, color, color) }

    /// A darker, the same and a lighter shade of one colour from a colour picker.
    init(shadesOf color: CGColor) {
        let space = CGColorSpace(name: CGColorSpace.linearSRGB)!
        let parts = color.converted(to: space, intent: .defaultIntent, options: nil)?.components ?? [1, 1, 1]
        second = SIMD3(Float(parts[0]), Float(parts[1]), Float(parts[2])).clamped(lowerBound: .zero, upperBound: .one)
        first = second * 0.6
        third = second + (1 - second) * 0.3
    }

    /// The middle colour, for a colour picker.
    var mainColor: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.linearSRGB)!,
                components: [CGFloat(second.x), CGFloat(second.y), CGFloat(second.z), 1])!
    }

    var shaderValue: Palette { Palette(first: first, second: second, third: third) }

    /// Hex colours are sRGB. Light can only be added in linear RGB.
    private static func linear(_ hex: UInt32) -> SIMD3<Float> {
        func channel(_ shift: UInt32) -> Float {
            let value = Float((hex >> shift) & 0xFF) / 255
            return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return SIMD3(channel(16), channel(8), channel(0))
    }
}

/// The colours of the whole scene. Add your own theme as another `static let`.
struct SnowColors: Equatable, Sendable {
    var snowflakes: SnowPalette
    /// The big round lights.
    var bokeh: SnowPalette
    /// Fast splinters of ice.
    var glints: SnowPalette
    /// Fine snow dust.
    var dust: SnowPalette
    /// Shadow, body and lit edge of the smoke.
    var smoke: SnowPalette

    static let golden = SnowColors(
        snowflakes: SnowPalette(0xFF9A3C, 0xFFB45A, 0xFFD9A0),
        bokeh: SnowPalette(0xFF7A2A, 0xFF9A28, 0xFFC83C),
        glints: SnowPalette(0x0828FF, 0x0C48FF, 0x1878FF),
        dust: SnowPalette(0xFFB450, 0x9CB8F0, 0xE6F0FF),
        smoke: SnowPalette(0x2412B4, 0x06427A, 0x1458FF))

    static let ice = SnowColors(
        snowflakes: SnowPalette(0x0A40FF, 0x18A0FF, 0x8CF0FF),
        bokeh: SnowPalette(0xFF9CC8, 0xD9C4FF, 0x9CB8FF),
        glints: SnowPalette(0x0A40FF, 0x1890FF, 0x30D8FF),
        dust: SnowPalette(0x4C8CFF, 0x78B4FF, 0xC8E4FF),
        smoke: SnowPalette(0x2A12C0, 0x04606E, 0x1C8CFF))
}
