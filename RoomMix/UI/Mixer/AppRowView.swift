import AppKit
import SwiftUI

/// Строка источника: иконка, имя, процент; mute + слайдер 0-150 %; индикатор уровня.
struct AppRowView: View {
    let source: AudioSource
    @Bindable var channel: MixerChannel

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(nsImage: AppIconCache.shared.icon(for: source))
                .resizable()
                .frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(source.name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 4)
                    Text("\(Int((channel.volume * 100).rounded())) %")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Button {
                        channel.isMuted.toggle()
                    } label: {
                        Image(systemName: channel.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .frame(width: 18)
                    }
                    .buttonStyle(.borderless)
                    .help(channel.isMuted ? "Включить звук" : "Выключить звук")
                    .accessibilityLabel(channel.isMuted ? "Включить звук" : "Выключить звук")

                    Slider(value: $channel.volume, in: 0...MixerChannel.maxVolume)
                        .controlSize(.small)
                        .accessibilityLabel("Громкость \(source.name)")
                }
                LevelMeterView(level: channel.level, isMuted: channel.isMuted)
            }
        }
    }
}

/// `NSWorkspace.icon(forFile:)` недешёвый - кэшируем по bundle ID.
@MainActor
final class AppIconCache {
    static let shared = AppIconCache()

    private var cache: [String: NSImage] = [:]

    func icon(for source: AudioSource) -> NSImage {
        if let cached = cache[source.id] { return cached }
        let icon: NSImage
        if let path = source.bundlePath {
            icon = NSWorkspace.shared.icon(forFile: path)
        } else {
            icon = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
        }
        cache[source.id] = icon
        return icon
    }
}
