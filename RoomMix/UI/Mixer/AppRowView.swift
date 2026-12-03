import AppKit
import SwiftUI

/// Строка источника: иконка, имя, процент; mute + слайдер 0-150 %; индикатор уровня.
/// Один компонент для поповера и боковой панели окна "Комната".
struct AppRowView: View {
    let source: AudioSource
    @Bindable var channel: MixerChannel
    let isHeadphones: Bool
    /// Иконку и имя можно перетащить на план комнаты (только в окне, где план есть).
    var dragsToRoom = false
    let setRoom: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            icon
                .modifier(RoomDragHandle(source: source, isEnabled: dragsToRoom))
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(source.name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .modifier(RoomDragHandle(source: source, isEnabled: dragsToRoom))
                    Spacer(minLength: 4)
                    VolumeResetButton(channel: channel)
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

                    RoomToggle(isOn: channel.prefersRoom, isAvailable: isHeadphones, failed: channel.roomFailed) {
                        // После сбоя клик - новая попытка включить комнату.
                        setRoom(channel.roomFailed || !channel.prefersRoom)
                    }
                }
                LevelMeterView(level: channel.level, isMuted: channel.isMuted)
            }
        }
        .contextMenu {
            Button("Громкость 100 %") { channel.volume = 1 }
                .disabled(MixerChannel.isUnity(channel.volume))
        }
    }
}

extension AppRowView {
    fileprivate var icon: some View {
        Image(nsImage: AppIconCache.shared.icon(for: source))
            .resizable()
            .frame(width: 20, height: 20)
    }
}

/// Ручка перетаскивания строки на план: только иконка и имя - ползунок громкости не должен начинать drag.
private struct RoomDragHandle: ViewModifier {
    let source: AudioSource
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .draggable(source.id) {
                    Image(nsImage: AppIconCache.shared.icon(for: source))
                        .resizable()
                        .frame(width: 36, height: 36)
                }
                .help("Перетащите на план, чтобы поставить в комнату")
        } else {
            content
        }
    }
}

/// Процент громкости. Не 100 % - это кнопка, которая возвращает 100 % (gain меняется с ramp, без щелчка).
private struct VolumeResetButton: View {
    let channel: MixerChannel

    var body: some View {
        let label = Text("\(Int((channel.volume * 100).rounded())) %")
            .font(.caption)
            .monospacedDigit()
        if MixerChannel.isUnity(channel.volume) {
            label.foregroundStyle(.secondary)
        } else {
            Button { channel.volume = 1 } label: { label }
                .buttonStyle(.borderless)
                .help("Громкость 100 %")
                .accessibilityLabel("Громкость \(Int((channel.volume * 100).rounded())) %")
                .accessibilityHint("Вернуть 100 %")
        }
    }
}

/// Переключатель Микшер / Комната. Без наушников неактивен, выбор пользователя при этом сохраняется.
private struct RoomToggle: View {
    let isOn: Bool
    let isAvailable: Bool
    /// Ветка комнаты не ожила после пересборки движка - источник временно в стерео.
    let failed: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: failed && isOn ? "exclamationmark.triangle" : "circle.dotted.circle")
                .symbolVariant(isOn && isAvailable && !failed ? .fill : .none)
                .foregroundStyle(isOn && isAvailable && !failed ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .frame(width: 18)
        }
        .buttonStyle(.borderless)
        .disabled(!isAvailable)
        .help(helpText)
        .accessibilityLabel("Комната")
        .accessibilityValue(isOn ? "включена" : "выключена")
    }

    private var helpText: String {
        guard isAvailable else { return "Комната доступна только в наушниках" }
        if failed && isOn { return "Комната дала сбой, источник играет в стерео · нажмите, чтобы попробовать снова" }
        return isOn ? "В комнате · нажмите, чтобы вернуть в микшер" : "Поместить в комнату"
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
