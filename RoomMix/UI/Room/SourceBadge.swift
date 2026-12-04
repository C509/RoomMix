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
    /// Кольца «Фон» и выделения - снаружи иконки на `Spacing.xs`.
    private static let ringOutset = Spacing.xs
    /// Насколько иконка крупнее / мельче на самой большой высоте.
    private static let liftScale: CGFloat = 0.2

    @State private var dragStart: CGSize?

    var body: some View {
        let position = channel.position ?? .front
        let offset = RoomGeometry.offset(for: position, outer: outer)
        let lift = CGFloat(position.y / RoomGeometry.maxHeight) // -1...1
        // Выше - крупнее: ×0,8…×1,2. Подпись высоты - под иконкой с учётом масштаба.
        let scale = 1 + Self.liftScale * lift
        let labelOffset = Self.size / 2 * scale + Spacing.m

        // Центр иконки - ровно точка источника: подпись высоты висит под ней, а не сдвигает её вверх.
        ZStack {
            Image(nsImage: AppIconCache.shared.icon(for: source))
                .resizable()
                .frame(width: Self.size, height: Self.size)
                // "Фон" - приглушённый: почти без цвета, полупрозрачный, с пунктирной обводкой.
                .saturation(channel.isBackground ? 0.2 : 1)
                .opacity(channel.isMuted ? 0.4 : (channel.isBackground ? 0.55 : 1))
                .overlay {
                    if channel.isBackground {
                        Circle()
                            .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                            .padding(-Self.ringOutset)
                    }
                }
                .overlay {
                    if isSelected {
                        Circle().strokeBorder(.tint, lineWidth: 2).padding(-Self.ringOutset)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if channel.isMuted {
                        Image(systemName: "speaker.slash.fill")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(Spacing.xs)
                            .background(.regularMaterial, in: .circle)
                            .offset(x: Spacing.xs, y: Spacing.xs)
                    }
                }
                // Высота: выше - крупнее и тень дальше; выделенный - мягкое свечение акцента.
                .shadow(color: .black.opacity(0.25), radius: 2 + 3 * max(0, lift), y: 1 + 4 * max(0, lift))
                .shadow(color: isSelected ? Color.accentColor.opacity(0.45) : .clear, radius: 8)
                .scaleEffect(scale)
        }
        .overlay {
            if position.y != 0 {
                Text(RoomGeometry.heightLabel(position.y))
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .fixedSize()
                    .offset(y: labelOffset)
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
        .accessibilityValue(accessibilityValue(position))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(.default, onSelect)
        .accessibilityAction(named: "Вернуть в микшер", onReturnToMixer)
        // Последним: `.position` растягивает вид на весь канвас, и модификаторы после него (hover, подсказка)
        // ловили бы курсор по всему плану - колесо доставалось верхней иконке, а не той, что под курсором.
        .position(x: center.x + offset.width, y: center.y + offset.height)
        // Сцена, «Фон», колесо высоты, строка, отпущенная на плане, - плавно; во время перетаскивания
        // самой иконки - без анимации, иначе она догоняет курсор. Звук сглаживает `PositionSmoother` отдельно.
        .animation(dragStart == nil ? .smooth(duration: 0.35) : nil, value: position)
    }

    /// "2,0 м, 25° справа, выше на +1 м, фон, препятствие: предмет, без звука".
    private func accessibilityValue(_ position: RoomPosition) -> String {
        var parts = [RoomGeometry.distanceLabel(position), RoomGeometry.directionLabel(position)]
        if position.y != 0 { parts.append("высота \(RoomGeometry.heightLabel(position.y))") }
        if channel.isBackground { parts.append("фон") }
        switch channel.barrier {
        case .none: break
        case .object: parts.append("препятствие: предмет")
        case .wall: parts.append("за стеной")
        }
        if channel.isMuted { parts.append("без звука") }
        return parts.joined(separator: ", ")
    }
}
