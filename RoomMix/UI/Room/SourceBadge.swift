import SwiftUI

/// Источник в комнате: круглая иконка приложения. Клик выделяет, перетаскивание - положение, двойной клик - обратно в микшер,
/// контекстное меню - "Фон" и препятствие. Фоновый источник чуть прозрачнее.
/// Высота видна масштабом и тенью (выше - крупнее, тень дальше) и подписью.
struct SourceBadge: View {
    let source: AudioSource
    let channel: MixerChannel
    let center: CGPoint
    let outer: CGFloat
    let isSelected: Bool
    let onSelect: () -> Void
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
                .overlay {
                    if isSelected {
                        Circle().stroke(.tint, lineWidth: 2).padding(-3)
                    }
                }
                .shadow(color: .black.opacity(0.25), radius: 2 + 3 * max(0, lift), y: 1 + 4 * max(0, lift))
                .scaleEffect(1 + 0.2 * lift)
                .opacity(channel.isMuted ? 0.5 : (channel.isBackground ? 0.7 : 1))
            if position.y != 0 {
                Text(RoomGeometry.heightLabel(position.y))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .onHover(perform: onHover)
        .onTapGesture(count: 2, perform: onReturnToMixer)
        // Одиночный клик не ждёт, пока система решит, что это не двойной.
        .simultaneousGesture(TapGesture().onEnded(onSelect))
        .contextMenu {
            Toggle("Фон", isOn: Binding(get: { channel.isBackground }, set: { onBackground($0) }))
            Picker("Препятствие", selection: Binding(get: { channel.barrier }, set: { channel.barrier = $0 })) {
                Text("Нет").tag(AcousticsModel.Barrier.none)
                Text("Предмет").tag(AcousticsModel.Barrier.object)
                Text("За стеной").tag(AcousticsModel.Barrier.wall)
            }
            Divider()
            Button("Громкость 100 %") { channel.volume = 1 }
                .disabled(MixerChannel.isUnity(channel.volume))
            Button("Вернуть в микшер", action: onReturnToMixer)
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .named(RoomCanvas.coordinateSpace))
                .onChanged { value in
                    // От положения иконки в начале жеста, а не от курсора: иконка не прыгает под палец.
                    if dragStart == nil { onSelect() }
                    let start = dragStart ?? offset
                    dragStart = start
                    let drag = CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height)
                    channel.position = RoomGeometry.position(forOffset: drag, outer: outer, height: position.y)
                }
                .onEnded { _ in dragStart = nil }
        )
        .help("\(source.name) · \(RoomGeometry.distanceLabel(position)) · двойной клик - в микшер")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(source.name)
        .accessibilityValue("\(RoomGeometry.distanceLabel(position)), \(RoomGeometry.directionLabel(position))")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(.default, onSelect)
        .accessibilityAction(named: "Вернуть в микшер", onReturnToMixer)
        // Последним: `.position` растягивает вид на весь канвас, и модификаторы после него (hover, подсказка)
        // ловили бы курсор по всему плану - колесо доставалось верхней иконке, а не той, что под курсором.
        .position(x: center.x + offset.width, y: center.y + offset.height)
    }
}
