import SwiftUI

/// Боковая панель окна "Комната": те же строки, что в поповере, плюс выделение источника
/// (общее с канвасом и инспектором).
struct MixerSidebar: View {
    let store: AppAudioStore
    @Binding var selection: String?

    var body: some View {
        List(selection: $selection) {
            ForEach(store.sources) { source in
                if let channel = store.channel(for: source) {
                    AppRowView(source: source, channel: channel, isHeadphones: store.isHeadphones) {
                        store.setRoom($0, for: channel)
                    }
                    .padding(.vertical, 4)
                    .tag(source.id)
                }
            }
        }
        .overlay {
            if store.sources.isEmpty {
                ContentUnavailableView(
                    "Нет источников звука",
                    systemImage: "speaker.slash",
                    description: Text("Приложения появятся здесь, когда начнут играть.")
                )
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !store.isHeadphones, store.sources.contains(where: { store.channel(for: $0)?.prefersRoom == true }) {
                Label("Комната работает только в наушниках - источники играют в стерео", systemImage: "headphones")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding()
            }
        }
        .animation(.default, value: store.sources.map(\.id))
        .navigationSplitViewColumnWidth(min: 240, ideal: 270, max: 360)
    }
}
