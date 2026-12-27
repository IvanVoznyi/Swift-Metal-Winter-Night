import MetalKit
import SwiftUI

/// The snow as a SwiftUI view. The same code runs on macOS and iOS.
struct SnowView {
    var configuration = SnowConfiguration()
    /// The view tells its owner if the screen can show HDR at all.
    @Binding var hasHDRScreen: Bool

    @MainActor
    final class Coordinator {
        var renderer: SnowRenderer?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor
    private func makeView(_ coordinator: Coordinator) -> MTKView {
        let view = MTKView(frame: .zero, device: MTLCreateSystemDefaultDevice())
        view.colorPixelFormat = SnowRenderer.outputPixelFormat
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        view.preferredFramesPerSecond = 120   // capped to what the display supports
        guard let device = view.device else {
            assertionFailure("Metal is not available on this device")
            return view
        }
        do {
            let renderer = try SnowRenderer(device: device)
            coordinator.renderer = renderer   // MTKView holds its delegate weakly
            view.delegate = renderer
            renderer.onHDRScreenChange = { hasHDRScreen = $0 }
        } catch {
            assertionFailure("Could not create the snow renderer: \(error)")
        }
        return view
    }

    @MainActor
    private func update(_ view: MTKView, _ coordinator: Coordinator) {
        coordinator.renderer?.configuration = configuration
        view.isPaused = configuration.isPaused
        view.setHDR(configuration.isHDROn && hasHDRScreen)
    }
}

#if os(macOS)
extension SnowView: NSViewRepresentable {
    func makeNSView(context: Context) -> MTKView { makeView(context.coordinator) }
    func updateNSView(_ view: MTKView, context: Context) { update(view, context.coordinator) }
}
#else
extension SnowView: UIViewRepresentable {
    func makeUIView(context: Context) -> MTKView { makeView(context.coordinator) }
    func updateUIView(_ view: MTKView, context: Context) { update(view, context.coordinator) }
}
#endif
