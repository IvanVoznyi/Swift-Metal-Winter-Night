import SwiftUI

@main
struct WinterSnowApp: App {
    var body: some Scene {
        #if os(macOS)
        WindowGroup {
            ContentView()
                .frame(minWidth: 320, minHeight: 280)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1138, height: 640)   // 16:9
        #else
        WindowGroup {
            ContentView()
                .statusBarHidden()
                .persistentSystemOverlays(.hidden)
        }
        #endif
    }
}
