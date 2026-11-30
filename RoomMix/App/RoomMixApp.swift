import SwiftUI

@main
struct RoomMixApp: App {
    @State private var store: AppAudioStore

    init() {
        // Мониторинг стартует сразу, а не при первом открытии поповера.
        let store = AppAudioStore()
        store.start()
        _store = State(initialValue: store)
    }

    var body: some Scene {
        MenuBarExtra("RoomMix", systemImage: "slider.horizontal.3") {
            MixerPopoverView(store: store)
        }
        .menuBarExtraStyle(.window)

        Window("Комната", id: RoomWindowView.windowID) {
            RoomWindowView(store: store)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
    }
}
