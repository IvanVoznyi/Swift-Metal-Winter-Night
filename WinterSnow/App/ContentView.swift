import SwiftUI

struct ContentView: View {
    /// The look at the start: `.arcticWind`, `.goldenNight` or your own.
    @State private var configuration = SnowConfiguration.goldenNight
    @State private var showsText = true
    @State private var showsSettings = false
    @State private var hasHDRScreen = false

    var body: some View {
        ZStack {
            SnowView(configuration: configuration, hasHDRScreen: $hasHDRScreen)
                .accessibilityElement()
                .accessibilityLabel("Animated snowflakes and glowing lights in blue smoke")

            Text("Merry Christmas!")
                .font(.system(size: 64, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.8), radius: 12, y: 6)
                .padding(.horizontal, 32)
                .opacity(showsText ? 1 : 0)
                .accessibilityHidden(!showsText)
        }
        .ignoresSafeArea()
        .overlay(alignment: .topTrailing) {
            VStack(alignment: .trailing, spacing: 12) {
                HStack(spacing: 12) {
                    button("slider.horizontal.3", showsSettings ? "Hide settings" : "Show settings") {
                        showsSettings.toggle()
                    }
                    button(showsText ? "eye.slash" : "eye", showsText ? "Hide text" : "Show text") {
                        showsText.toggle()
                    }
                }
                if showsSettings {
                    SettingsPanel(configuration: $configuration, hasHDRScreen: hasHDRScreen)
                        .transition(.opacity)
                }
            }
            .padding()
        }
        .background(.black)
    }

    private func button(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.3), action)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.25), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .opacity(0.6)                          // 40% transparent
        .accessibilityLabel(label)
    }
}

#Preview {
    ContentView()
}
