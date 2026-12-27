import SwiftUI

/// Changes the configuration while the snow is falling.
struct SettingsPanel: View {
    @Binding var configuration: SnowConfiguration
    /// HDR needs a screen that can be brighter than normal white.
    var hasHDRScreen: Bool

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    preset("Arctic Wind", .arcticWind)
                    preset("Golden Night", .goldenNight)
                }

                title("Light")
                toggle("Glow", \.isGlowOn)
                toggle("Shine", \.isShineOn)
                toggle("HDR", \.isHDROn).disabled(!hasHDRScreen)
                if !hasHDRScreen {
                    Text("This screen has no extra brightness.").font(.caption).foregroundStyle(.secondary)
                }

                title("Colours")
                color("Snowflakes", \.snowflakes)
                color("Big circles", \.bokeh)
                color("Ice splinters", \.glints)
                color("Dust", \.dust)
                color("Smoke", \.smoke)

                title("How many")
                slider("Snowflakes", \.amounts.snowflakes, 0...SnowField.reserve)
                slider("Big circles", \.amounts.bokeh, 0...SnowField.reserve)
                slider("Ice splinters", \.amounts.glints, 0...SnowField.reserve)
                slider("Dust", \.amounts.dust, 0...SnowField.reserve)

                title("Movement")
                slider("Speed", \.speed, 0...3)
                slider("Chaos", \.chaos, 0...3)
                slider("Swing", \.swing, 0...3)
                slider("Wind to the right", \.breeze.x, -300...300)
                slider("Wind down", \.breeze.y, -300...300)
                slider("Heartbeat", \.pulse, 0...2)
                slider("Camera", \.cameraSway, 0...3)

                title("Look")
                slider("Blur", \.blur, 0...3)
                slider("Smoke", \.smoke, 0...3)
                slider("Collisions", \.collisions, 0...2)
                slider("Glow", \.bloom, 0...4).disabled(!configuration.isGlowOn)
                slider("Shine", \.shine, 0...3).disabled(!configuration.isShineOn)
                slider("Brightness", \.brightness, 0.2...3)
            }
            .padding(18)
        }
        .frame(maxWidth: 300, maxHeight: 460)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .font(.callout)
        .environment(\.colorScheme, .dark)
    }

    private func preset(_ name: String, _ value: SnowConfiguration) -> some View {
        let value = value.keepingSwitches(of: configuration)
        return Button { configuration = value } label: {
            Text(name)
                .fontWeight(.semibold)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(.white.opacity(configuration == value ? 0.35 : 0.12), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(configuration == value ? .isSelected : [])
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.headline).padding(.top, 6).accessibilityAddTraits(.isHeader)
    }

    private func toggle(_ name: String, _ value: WritableKeyPath<SnowConfiguration, Bool>) -> some View {
        let isOn = Binding(get: { configuration[keyPath: value] }, set: { configuration[keyPath: value] = $0 })
        return HStack {
            Text(name).accessibilityHidden(true)
            Spacer()
            Toggle(name, isOn: isOn).labelsHidden().toggleStyle(.switch)
        }
    }

    private func color(_ name: String, _ palette: WritableKeyPath<SnowColors, SnowPalette>) -> some View {
        let selection = Binding<CGColor>(
            get: { configuration.colors[keyPath: palette].mainColor },
            set: { configuration.colors[keyPath: palette] = SnowPalette(shadesOf: $0) })
        return HStack {
            Text(name).accessibilityHidden(true)
            Spacer()
            ColorPicker(name, selection: selection, supportsOpacity: false).labelsHidden()
        }
    }

    private func slider(_ name: String, _ value: WritableKeyPath<SnowConfiguration, Float>,
                        _ range: ClosedRange<Float>) -> some View {
        let number = configuration[keyPath: value]
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(name)
                Spacer()
                Text(number, format: .number.precision(.fractionLength(range.upperBound > 10 ? 0 : 2)))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .accessibilityHidden(true)
            Slider(value: Binding(get: { number }, set: { configuration[keyPath: value] = $0 }), in: range)
                .accessibilityLabel(name)
        }
    }
}
