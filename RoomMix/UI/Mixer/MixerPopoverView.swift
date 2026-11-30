import SwiftUI

/// Содержимое поповера: звучащие приложения с громкостью, mute и уровнем.
struct MixerPopoverView: View {
    let store: AppAudioStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.sources.isEmpty {
                Text("Нет источников звука")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(store.sources) { source in
                    if let channel = store.channel(for: source) {
                        AppRowView(source: source, channel: channel)
                    }
                }
            }
            Divider()
            Button("Выйти") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding()
        .frame(width: 320, alignment: .leading)
        .animation(.default, value: store.sources.map(\.id))
        .onAppear { store.setMetering(true) }
        .onDisappear { store.setMetering(false) }
    }
}
