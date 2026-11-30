import SwiftUI

/// Источник в комнате: круглая иконка приложения. Перетаскивание - положение, двойной клик - обратно в микшер,
/// контекстное меню - "Фон" и препятствие. Фоновый источник чуть прозрачнее.
/// Высота видна масштабом и тенью (выше - крупнее, тень дальше) и подписью.
struct SourceBadge: View {
    let source: AudioSource
    let channel: MixerChannel
    let center: CGPoint
    let outer: CGFloat
    let onHover: (Bool) -> Void
    let onReturnToMixer: () -> Void
    let onBackground: (Bool) -> Void

    private static let size: CGFloat = 36

    @State private var dragStart: CGSize?

    var body: some View {
        let position = channel.position ?? .front
        let offset = RoomGeometry.offset(for: position, outer: outer)
        let lift = CGFloat(position.y / RoomGeometry.maxHeight) // -1...1

        VStack(spacing: 2) {
            Image(nsImage: AppIconCache.shared.icon(for: source))
                .resizable()
                .frame(width: Self.size, height: Self.size)
                .clipShape(.circle)
                .background(.thinMaterial, in: .circle)
                .shadow(color: .black.opacity(0.25), radius: 2 + 3 * max(0, lift), y: 1 + 4 * max(0, lift))
                .scaleEffect(1 + 0.2 * lift)
                .opacity(channel.isMuted ? 0.5 : (channel.isBackground ? 0.7 : 1))
            if position.y != 0 {
                Text(heightLabel(position.y))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .position(x: center.x + offset.width, y: center.y + offset.height)
        .onHover(perform: onHover)
        .onTapGesture(count: 2, perform: onReturnToMixer)
        .contextMenu {
            Toggle("Фон", isOn: Binding(get: { channel.isBackground }, set: { onBackground($0) }))
            Picker("Препятствие", selection: Binding(get: { channel.barrier }, set: { channel.barrier = $0 })) {
                Text("Нет").tag(AcousticsModel.Barrier.none)
                Text("Предмет").tag(AcousticsModel.Barrier.object)
                Text("За стеной").tag(AcousticsModel.Barrier.wall)
            }
            Divider()
            Button("Вернуть в микшер", action: onReturnToMixer)
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(RoomCanvas.coordinateSpace))
                .onChanged { value in
                    // От положения иконки в начале жеста, а не от курсора: иконка не прыгает под палец.
                    let start = dragStart ?? offset
                    dragStart = start
                    let drag = CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height)
                    channel.position = RoomGeometry.position(forOffset: drag, outer: outer, height: position.y)
                }
                .onEnded { _ in dragStart = nil }
        )
        .help("\(source.name) · \(String(format: "%.1f м", position.horizontalDistance)) · двойной клик - в микшер")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(source.name)
        .accessibilityValue(String(format: "%.1f м", position.horizontalDistance))
        .accessibilityAction(named: "Вернуть в микшер", onReturnToMixer)
    }

    private func heightLabel(_ y: Float) -> String {
        String(format: "%+.2g м", y)
    }
}
