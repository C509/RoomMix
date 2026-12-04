import AppKit
import SwiftUI

/// Строка источника: иконка, имя, процент; mute + слайдер 0-150 % с индикатором уровня под ним; комната.
/// Один компонент для поповера и боковой панели окна "Комната": одна высота, сетка `Spacing`.
/// Типографика: имя - `.body`, процент - `.callout` моноширинными цифрами, вторичным цветом (или кнопкой).
struct AppRowView: View {
    let source: AudioSource
    @Bindable var channel: MixerChannel
    let isHeadphones: Bool
    /// Иконку и имя можно перетащить на план комнаты (только в окне, где план есть).
    var dragsToRoom = false
    let setRoom: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.s) {
                icon
                // Цвета заданы явно: в поповере и в sidebar-списке окна системные цвета текста и кнопок разные.
                Text(source.name)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: Spacing.s)
                VolumeResetButton(channel: channel)
            }
            .modifier(RoomDragHandle(source: source, isEnabled: dragsToRoom))
            VStack(spacing: Metrics.meterGap) {
                HStack(spacing: Spacing.s) {
                    Button {
                        channel.isMuted.toggle()
                    } label: {
                        Image(systemName: channel.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .foregroundStyle(.primary)
                            .frame(width: Metrics.iconSize) // колонка иконки приложения
                            .contentShape(.rect) // у `.plain` клик - по всей колонке, а не по контуру значка
                    }
                    .buttonStyle(.plain) // `.borderless` в поповере красит значок серым, в окне - нет
                    .help(channel.isMuted ? "Включить звук" : "Выключить звук")
                    .accessibilityLabel(channel.isMuted ? "Включить звук" : "Выключить звук")

                    // `labelsHidden` обязателен: в строке List у ползунка без него слева пустое место под подпись,
                    // и дорожка сдвигалась относительно индикатора.
                    Slider(value: $channel.volume, in: 0...MixerChannel.maxVolume)
                        .labelsHidden()
                        .controlSize(Metrics.sliderSize)
                        .accessibilityLabel("Громкость \(source.name)")

                    RoomToggle(isOn: channel.prefersRoom, isAvailable: isHeadphones, failed: channel.roomFailed) {
                        // После сбоя клик - новая попытка включить комнату.
                        setRoom(channel.roomFailed || !channel.prefersRoom)
                    }
                }
                // Индикатор уровня - под ползунком, ровно по ширине его дорожки (колонки mute и комнаты по бокам
                // одной ширины `iconSize`). В раскладке, а не `overlay` + `offset`: иначе низ строки - ползунок,
                // и рамка выделения прижималась к индикатору.
                LevelMeterView(level: channel.level, isMuted: channel.isMuted)
                    .padding(.horizontal, Metrics.iconSize + Spacing.s)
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
            .frame(width: Metrics.iconSize, height: Metrics.iconSize)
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
                .accessibilityHint("Можно перетащить на план комнаты")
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
            .font(.callout)
            .monospacedDigit()
        if MixerChannel.isUnity(channel.volume) {
            label.foregroundStyle(.secondary)
        } else {
            Button { channel.volume = 1 } label: { label.foregroundStyle(.primary) }
                .buttonStyle(.plain) // см. кнопку mute: один цвет в поповере и окне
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
                .frame(width: Metrics.iconSize)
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
            // /Applications/Safari.app - ссылка на Cryptex: иконка ссылки рисуется со стрелкой псевдонима.
            icon = NSWorkspace.shared.icon(forFile: URL(filePath: path).resolvingSymlinksInPath().path(percentEncoded: false))
        } else {
            icon = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil) ?? NSImage()
        }
        cache[source.id] = icon
        return icon
    }
}
