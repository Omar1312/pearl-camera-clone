import SwiftUI

@main
struct PearlCameraApp: App {
    @StateObject private var store = ShotStore()

    var body: some Scene {
        WindowGroup {
            CameraView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
        }
    }
}
