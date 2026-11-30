import SwiftUI

@main
struct RoomMixApp: App {
    var body: some Scene {
        MenuBarExtra("RoomMix", systemImage: "slider.horizontal.3") {
            PlaceholderPopoverView()
        }
        .menuBarExtraStyle(.window)
    }
}

/// Временное содержимое поповера до появления микшера (этап 2).
private struct PlaceholderPopoverView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("RoomMix", systemImage: "slider.horizontal.3")
                .font(.headline)
            Text("Нет источников звука")
                .foregroundStyle(.secondary)
            Divider()
            Button("Выйти") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding()
        .frame(width: 320, alignment: .leading)
    }
}
