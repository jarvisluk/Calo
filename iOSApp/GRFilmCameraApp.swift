#if os(iOS)
import SwiftUI
import GRFilmCore

@main
struct GRFilmCameraApp: App {
    @State private var presetStore: PresetStore
    @State private var camera: CameraSessionManager

    init() {
        let store = PresetStore()
        _presetStore = State(initialValue: store)
        _camera = State(initialValue: CameraSessionManager(presetStore: store))
    }

    var body: some Scene {
        WindowGroup {
            CameraMainView(camera: camera)
                .preferredColorScheme(.dark)
                .tint(.appleCameraYellow)
        }
    }
}
#endif
