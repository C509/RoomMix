import SwiftUI

/// Содержимое поповера: звучащие приложения с громкостью, mute и уровнем.
struct MixerPopoverView: View {
    let store: AppAudioStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.sources.isEmpty {
                Text("Нет источников звука")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(store.sources) { source in
                    if let channel = store.channel(for: source) {
                        AppRowView(source: source, channel: channel, isHeadphones: store.isHeadphones) {
                            store.setRoom($0, for: channel)
                        }
                    }
                }
            }
            Divider()
            if !store.isHeadphones, store.sources.contains(where: { store.channel(for: $0)?.prefersRoom == true }) {
                Label("Комната работает только в наушниках - источники играют в стерео", systemImage: "headphones")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Комната") {
                    openWindow(id: RoomWindowView.windowID)
                    NSApplication.shared.activate()
                }
                Spacer()
                Button("Выйти") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut("q")
                #if DEBUG
                DebugMenu(store: store)
                #endif
            }
        }
        .padding()
        .frame(width: 320, alignment: .leading)
        .animation(.default, value: store.sources.map(\.id))
        .onAppear { store.setMetering(true) }
        .onDisappear { store.setMetering(false) }
    }
}

#if DEBUG
/// Только в Debug-сборке: задержка end-to-end и состояние колец по источникам.
private struct DebugMenu: View {
    let store: AppAudioStore

    var body: some View {
        Menu {
            if let info = store.engineInfo {
                Text("Выход: \(info.bufferFrames) кадров @ \(String(Int(info.sampleRate))) Гц, устройство \(ms(info.deviceLatency))")
            }
            if let head = store.headDebug {
                Text(String(
                    format: "Голова: %.0f Гц, сэмпл %.1f мс · yaw %.0f° pitch %.0f° roll %.0f°",
                    head.updatesPerSecond, head.sampleAge * 1000, head.head.yaw, head.head.pitch, head.head.roll
                ))
            }
            ForEach(store.sources) { source in
                if let stats = store.channel(for: source)?.debugStats {
                    Text(line(name: source.name, stats: stats))
                }
            }
        } label: {
            Image(systemName: "ladybug")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Debug")
    }

    private func line(name: String, stats: SourceStream.Stats) -> String {
        let device = store.engineInfo?.deviceLatency ?? 0
        let latency = stats.pipeline.map { "\(ms($0 + device)) (конвейер \(ms($0)))" } ?? "—"
        return "\(name): \(latency) · буфер \(ms(stats.fill)) · underrun \(stats.underrunFrames) · overflow \(stats.overflowFrames)"
    }

    private func ms(_ seconds: Double) -> String {
        String(format: "%.1f мс", seconds * 1000)
    }
}
#endif
